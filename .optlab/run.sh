#!/usr/bin/env bash
# L3 h9 (7th agent): per-request closure costs of the analyzer worker after #862/#863/#874, on the stacked tree
# gate = all7 + p0a (#862) + paths (#863) + gate (#874) + knob (optlab: /tmp/optlab-store-on puts the store back on for
# every request; absent, the tool is gate's). Arms:
#   once  = gate + once.patch: each summary read and parsed once per request (own SummaryDataStore for the resolver, the
#           collection opened without summary paths, the first library context takes the parsed bundles and the SDK's)
#   pub   = gate + pub.patch: in summary mode the pubspec stubs list only the packages the checked files mention
#           (the analyzer parses the root and the package stub on every request; both listed every closure package)
#   salt  = gate + salt.patch: request salt and summary identity hashed as a stream from lines kept per path+digest
#           (built only here for its check and to see it build; timed in h10 with the store on)
# Sections: seed (tools of each arm into its disk cache; an arm that does not build is left out), check (salt arm with
# /tmp/optlab-salt-check and the store on everywhere: old and new salts/identities compared in every request), diag
# (findings of every arm against gate), w1 (1,000 one-file libraries, clean lint x5, arms gate/once/pub, outputs hashed).
set -euo pipefail
export SECTION_LIMIT=1000 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; F="$HEAD/.optlab/flow.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
ALL="gate once pub salt"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
declare -A EXTRA_P=([gate]="" [once]="once" [pub]="pub" [salt]="salt")
rd() { echo "$GITHUB_WORKSPACE/arm-$1/rules_dart"; }
ok_arms() { cat "$OUT/arms.ok"; }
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
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  local a
  for a in $ALL; do
    arm "$a" "${STACK[@]}" ${EXTRA_P[$a]}
    python3 "$HEAD/.optlab/gen_l1.py" "$W/seed-$a" "$(rd "$a")" --layers 1
    diagws "$W/diag-$a" "$(rd "$a")"
  done
  for a in gate once pub; do python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "$(rd "$a")" --layers 50; timing "$W/$a"; done
}
seed() {
  local a good=""
  for a in $ALL; do
    if (cd "$W/seed-$a"; B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1); then
      good="$good $a"; say "seed $a: $(pick processes "$OUT/seed-$a.txt" | tail -1)"
      cp -r "$W/$a.cache" "$W/diag-$a.cache"
    else
      say "ARM $a DOES NOT BUILD (left out):"; grep -E 'error|Error' "$OUT/seed-$a.txt" | grep -v '^INFO' | cut -c1-400 | head -30 | tee -a "$GITHUB_STEP_SUMMARY" || true
      tail -100 "$OUT/seed-$a.txt"
    fi
    (cd "$W/seed-$a"; B shutdown)
  done
  echo "$good" > "$OUT/arms.ok"; say "arms that build:$good"
  case " $good " in *" gate "*) ;; *) echo "gate does not build"; exit 1 ;; esac
}
check() { # the salt arm with the store on for every request, old and new salt/identity computed side by side
  case " $(ok_arms) " in *" salt "*) ;; *) say "check: salt arm not built"; return 0 ;; esac
  touch /tmp/optlab-store-on /tmp/optlab-salt-check
  local ws="$W/seed-salt" ob rc=0
  python3 "$HEAD/.optlab/gen_l1.py" "$W/chk-salt" "$(rd salt)" --layers 8 --files 3
  cp -r "$W/salt.cache" "$W/chk-salt.cache"
  (cd "$W/chk-salt"; B build --noshow_progress --disk_cache="$W/chk-salt.cache" "${X[@]}" //... > "$OUT/check-build.txt" 2>&1) || rc=$?
  # an API edit of the lowest layer, so that warm workers see changed digests
  echo 'int optlabCheck() => 1;' >> "$W/chk-salt/l0/p0_0/lib/x.dart"
  (cd "$W/chk-salt"; B build --noshow_progress --disk_cache="$W/chk-salt.cache" "${X[@]}" //... >> "$OUT/check-build.txt" 2>&1) || rc=$?
  ob=$(cd "$W/chk-salt" && B info output_base 2>/dev/null)
  cat "$ob"/bazel-workers/worker-*.log > "$OUT/check-workers.log" 2>/dev/null || true
  (cd "$W/chk-salt"; B shutdown)
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  say "check (store on, 160 libs x 3 files, clean + API edit, build rc $rc): salt same $(grep -c 'optlab: salt same' "$OUT/check-workers.log" || true), SALT MISMATCH $(grep -c 'SALT MISMATCH' "$OUT/check-workers.log" || true), identity same $(grep -c 'optlab: identity same' "$OUT/check-workers.log" || true), IDENTITY MISMATCH $(grep -c 'IDENTITY MISMATCH' "$OUT/check-workers.log" || true)"
  [ "$rc" = 0 ] || { tail -60 "$OUT/check-build.txt"; return 1; }
}
diag() {
  local a
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  for a in $(ok_arms); do
    (cd "$W/diag-$a"; B build --noshow_progress -k --disk_cache="$W/diag-$a.cache" "${X[@]}" //... > "$OUT/diag-$a.txt" 2>&1 || true
     pick -E '^ *(info|warning|error) - | - [a-z_]+$' "$OUT/diag-$a.txt" | sort > "$OUT/diag-$a.findings"; B shutdown)
    say "diag $a: $(wc -l < "$OUT/diag-$a.findings") finding lines; $(pick -c 'ERROR:' "$OUT/diag-$a.txt") ERROR lines"
  done
  for a in $(ok_arms); do
    [ "$a" = gate ] && continue
    if diff "$OUT/diag-gate.findings" "$OUT/diag-$a.findings" > "$OUT/diag-$a.diff"; then say "diag $a: findings identical to gate"; else say "diag $a: FINDINGS DIFFER"; head -20 "$OUT/diag-$a.diff"; fi
  done
}
outputs() { # ARM WS: digests of every analysis output
  (cd "$2/bazel-bin" && find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' -o -name '*.stamp' \) -type f | sort | xargs sha256sum) > "$OUT/outputs-$1.txt"
}
w1() {
  local a args=()
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  # each arm's tools come from its own disk cache ($W/ARM.cache, written by seed; flow.py copies it fresh per round)
  for a in gate once pub; do case " $(ok_arms) " in *" $a "*) args+=("$a=$W/$a") ;; esac; done
  FLAGS="--disk_cache={ws}.run --remote_download_outputs=all" WTIME=1 GROUPS_=+dart_analyze BUDGET=780 python3 "$F" clean-lint-1000 clean 5 "${args[@]}"
  for a in gate once pub; do if [ -d "$W/$a/bazel-bin" ]; then outputs "$a" "$W/$a"; fi; done
  for a in once pub; do
    if [ -f "$OUT/outputs-$a.txt" ]; then say "outputs at 1,000, $a: $(wc -l < "$OUT/outputs-gate.txt") files, $(diff "$OUT/outputs-gate.txt" "$OUT/outputs-$a.txt" | grep -c '^[<>]' || true) lines differ from gate"; fi
  done
  for a in gate once pub; do if [ -d "$W/$a" ]; then (cd "$W/$a" && B shutdown); fi; done
}
smoke setup
section seed seed smoke
section check check seed
section diag diag seed
section w1 w1 seed
finish
