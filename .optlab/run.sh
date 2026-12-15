#!/usr/bin/env bash
# L3 h7: a request with few inputs besides its summaries runs without the analyzer store (gate.patch: fewer than 16
# non-summary inputs -> no store, salts, identity, sessions or memos for that request), on top of both = all7 + #862 + #863.
# h6 measured the store off altogether (--analysis-cache-mb=0) at 1,000 one-file libraries: summary workers -22 %, API edit
# wall -13 %. Here: arms both / gate. W1 1,000 one-file libraries: clean lint x5 (fresh workers, tools from a disk cache),
# outputs hashed, then an API edit of the lowest layer x6 on the warm workers. W2 200 libraries of 20 files (10 layers),
# whose requests keep the store: clean lint x2, body edit of the lowest layer x6 (should be equal). Diagnostics workspace.
set -euo pipefail
export SECTION_LIMIT=800 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; F="$HEAD/.optlab/flow.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
ARMS="both gate"
declare -A RD=([both]="$GITHUB_WORKSPACE/arm-both/rules_dart" [gate]="$GITHUB_WORKSPACE/arm-gate/rules_dart")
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
timing() { local m; for m in DartAnalyze DartAnalyzerSummary; do echo "build --worker_extra_flag=$m=--worker-timing"; done >> "$1/.bazelrc"; }
setup() {
  python3 -m py_compile "$F"
  arm both asp links s1 p0 fa b1 s3 p0a paths; arm gate asp links s1 p0 fa b1 s3 p0a paths gate
  local a
  for a in $ARMS; do
    python3 "$HEAD/.optlab/gen_l1.py" "$W/seed-$a" "${RD[$a]}" --layers 1
    python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "${RD[$a]}" --layers 50; timing "$W/$a"
    python3 "$HEAD/.optlab/gen_l1.py" "$W/${a}w2" "${RD[$a]}" --layers 10 --files 20; timing "$W/${a}w2"
    diagws "$W/diag-$a" "${RD[$a]}"
  done
}
seed() {
  local a
  for a in $ARMS; do
    (cd "$W/seed-$a"; B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 || { tail -100 "$OUT/seed-$a.txt"; exit 1; }
     pick processes "$OUT/seed-$a.txt" | tail -1; B shutdown)
    cp -r "$W/$a.cache" "$W/${a}w2.cache"; cp -r "$W/$a.cache" "$W/diag-$a.cache"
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
  if diff "$OUT/diag-both.findings" "$OUT/diag-gate.findings"; then say "diag gate: findings identical to both"; else say "diag gate: FINDINGS DIFFER"; fi
}
w1() {
  FLAGS="--disk_cache={ws}.run --remote_download_outputs=all" WTIME=1 GROUPS_=+dart_analyze BUDGET=560 python3 "$F" clean-lint-1000 clean 5 both="$W/both" gate="$W/gate"
  local a; for a in $ARMS; do outputs "$a" "$W/$a"; done
  say "outputs at 1,000, gate: $(wc -l < "$OUT/outputs-both.txt") files, $(diff "$OUT/outputs-both.txt" "$OUT/outputs-gate.txt" | grep -c '^[<>]' || true) lines differ from both"
  FLAGS="" WTIME=1 GROUPS_=+dart_analyze EDIT=l0/p0_1/lib/x.dart BUDGET=240 python3 "$F" api-edit-1000 api-edit 6 both="$W/both" gate="$W/gate"
  for a in $ARMS; do (cd "$W/$a" && B shutdown); done
}
w2() {
  FLAGS="--disk_cache={ws}.run --remote_download_outputs=all" WTIME=1 GROUPS_=+dart_analyze BUDGET=300 python3 "$F" clean-lint-w2 clean 2 both="$W/bothw2" gate="$W/gatew2"
  local a; for a in $ARMS; do outputs "${a}w2" "$W/${a}w2"; done
  say "outputs w2, gate: $(wc -l < "$OUT/outputs-bothw2.txt") files, $(diff "$OUT/outputs-bothw2.txt" "$OUT/outputs-gatew2.txt" | grep -c '^[<>]' || true) lines differ from both"
  FLAGS="" WTIME=1 GROUPS_=+dart_analyze EDIT=l0/p0_0/lib/x.dart BUDGET=150 python3 "$F" body-edit-w2 body-edit 6 both="$W/bothw2" gate="$W/gatew2"
  for a in $ARMS; do (cd "$W/${a}w2" && B shutdown); done
}
smoke setup
section seed seed smoke
section diag diag seed
section w1 w1 seed
section w2 w2 seed
finish
