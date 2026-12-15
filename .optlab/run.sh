#!/usr/bin/env bash
# L3 h3: what is left of the square after lane 2's fixes. p0a: the package config of a summary-mode analyze request names only
# the packages it stages (project_layout.dart), as #810 does for summary requests. paths: per-summary path work in the worker
# (a getcwd per relative --summary path in 5 places, and the symlink walk above every summary file read through the
# BoundedResourceProvider). Arms on lane 2's stacked tree: all7 (760 asp, 783, 802, 810, 812, 821, 822), p0a = all7 + p0a,
# both = p0a + paths. Clean lint pairs at 1,000 (50 layers) and 300 (15 layers) one-file packages, tools from a disk cache;
# outputs compared; a diagnostics workspace (100 packages, 2 files each, package:test tests, lints that read packages:
# implementation_imports, depend_on_referenced_packages, unnecessary_import, unused_import, a missing package) linted with -k
# in both arms, findings compared line for line.
set -euo pipefail
export SECTION_LIMIT=1300 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; F="$HEAD/.optlab/flow.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
ARMS="all7 p0a both"
declare -A RD=([all7]="$GITHUB_WORKSPACE/arm-all7/rules_dart" [p0a]="$GITHUB_WORKSPACE/arm-p0a/rules_dart" [both]="$GITHUB_WORKSPACE/arm-both/rules_dart")

diagws() { # DIR RULES: the diagnostics workspace
  python3 "$HEAD/.optlab/gen_l1.py" "$1" "$2" --layers 5 --files 2 --tests 10 --identity --options
  printf 'analyzer:\n  errors: {}\nlinter:\n  rules:\n    - implementation_imports\n    - depend_on_referenced_packages\n    - unnecessary_import\n    - always_specify_types\n    - avoid_relative_lib_imports\n' > "$1/analysis_options.yaml"
  cat > "$1/l4/p4_0/lib/bad.dart" <<'D'
import 'package:p0_1/src/f1.dart';
import 'package:p3_0/x.dart';
import 'package:p3_1/x.dart' as unused;
import 'package:p2_2/x.dart';
import 'package:nowhere/x.dart';
import 'package:test/test.dart';

final values = <int>[g1(1), f(2)];
int bad() => values.length;
D
}
setup() {
  python3 -m py_compile "$F"
  arm all7 asp links s1 p0 fa b1 s3; arm p0a asp links s1 p0 fa b1 s3 p0a; arm both asp links s1 p0 fa b1 s3 p0a paths
  local a
  for a in $ARMS; do
    python3 "$HEAD/.optlab/gen_l1.py" "$W/seed-$a" "${RD[$a]}" --layers 1
    python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "${RD[$a]}" --layers 50
    python3 "$HEAD/.optlab/gen_l1.py" "$W/${a}300" "${RD[$a]}" --layers 15
    diagws "$W/diag-$a" "${RD[$a]}"
  done
}
seed() {
  local a
  for a in $ARMS; do
    (cd "$W/seed-$a"; B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 || { tail -100 "$OUT/seed-$a.txt"; exit 1; }
     pick processes "$OUT/seed-$a.txt" | tail -1; B shutdown)
    cp -r "$W/$a.cache" "$W/${a}300.cache"; cp -r "$W/$a.cache" "$W/diag-$a.cache"
  done
}
outputs() { # ARM WS: digests of every analysis output
  (cd "$2/bazel-bin" && find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' -o -name '*.stamp' \) -type f | sort | xargs sha256sum) > "$OUT/outputs-$1.txt"
}
diag() {
  local a
  for a in $ARMS; do
    (cd "$W/diag-$a"; B build --noshow_progress -k --disk_cache="$W/diag-$a.cache" "${X[@]}" //... > "$OUT/diag-$a.txt" 2>&1 || true
     pick -E '^ *(info|warning|error) - | - [a-z_]+$' "$OUT/diag-$a.txt" | sort > "$OUT/diag-$a.findings"; B shutdown)
    say "diag $a: $(wc -l < "$OUT/diag-$a.findings") finding lines; $(pick -c 'ERROR:' "$OUT/diag-$a.txt") ERROR lines"
  done
  head -40 "$OUT/diag-all7.findings"
  for a in p0a both; do if diff "$OUT/diag-all7.findings" "$OUT/diag-$a.findings"; then say "diag $a: findings identical to all7"; else say "diag $a: FINDINGS DIFFER"; fi; done
}
pairs1000() {
  export FLAGS="--disk_cache={ws}.run --remote_download_outputs=all ${T[*]}" WTIME=1 GROUPS_=+dart_analyze
  BUDGET=720 python3 "$F" clean-lint-1000 clean 5 all7="$W/all7" p0a="$W/p0a" both="$W/both"
  local a; for a in $ARMS; do outputs "$a" "$W/$a"; (cd "$W/$a" && B shutdown); done
  for a in p0a both; do say "outputs at 1,000, $a: $(wc -l < "$OUT/outputs-all7.txt") files, $(diff "$OUT/outputs-all7.txt" "$OUT/outputs-$a.txt" | grep -c '^[<>]' || true) lines differ from all7"; done
}
pairs300() {
  export FLAGS="--disk_cache={ws}.run --remote_download_outputs=all ${T[*]}" WTIME=1 GROUPS_=+dart_analyze
  BUDGET=240 python3 "$F" clean-lint-300 clean 6 all7="$W/all7300" p0a="$W/p0a300" both="$W/both300"
  local a; for a in $ARMS; do outputs "${a}300" "$W/${a}300"; (cd "$W/${a}300" && B shutdown); done
  for a in p0a both; do say "outputs at 300, $a: $(wc -l < "$OUT/outputs-all7300.txt") files, $(diff "$OUT/outputs-all7300.txt" "$OUT/outputs-${a}300.txt" | grep -c '^[<>]' || true) lines differ from all7"; done
}
smoke setup
section seed seed smoke
section diag diag seed
section pairs1000 pairs1000 seed
section pairs300 pairs300 seed
finish
