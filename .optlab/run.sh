#!/usr/bin/env bash
# L3 h10 (7th agent), Bazel-level, on gate = all7 + #862 + #863 + #874 + knob (store as gate decides unless /tmp/optlab-store-on):
# w1: clean lint of 1,000 one-file libraries x5, gate vs all (= gate + once once2 pub salt dead), outputs hashed, plus the
# diagnostics workspace for all. w2: 200 libraries of 20 files (the gate keeps the store for these requests), gate vs salt,
# clean lint x4 + API edit of the lowest layer x6. tests: everything that covers the patches (stack + gatetests + once once2
# pub salt dead); a failing test runs again on stack + gatetests alone and its failing cases are compared.
set -euo pipefail
export SECTION_LIMIT=1100 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; F="$HEAD/.optlab/flow.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate)
rd() { echo "$GITHUB_WORKSPACE/arm-$1/rules_dart"; }
timing() { local m; for m in DartAnalyze DartAnalyzerSummary; do echo "build --worker_extra_flag=$m=--worker-timing"; done >> "$1/.bazelrc"; }
setup() {
  python3 -m py_compile "$F"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}" knob; arm salt "${STACK[@]}" knob salt; arm all "${STACK[@]}" knob once once2 pub salt dead
  arm tfull "${STACK[@]}" gatetests once once2 pub salt dead; arm tbase "${STACK[@]}" gatetests
  local a
  for a in gate salt all; do python3 "$HEAD/.optlab/gen_l1.py" "$W/seed-$a" "$(rd "$a")" --layers 1; done
  for a in gate all; do python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "$(rd "$a")" --layers 50; timing "$W/$a"; diagws "$W/diag-$a" "$(rd "$a")"; done
  for a in gate salt; do python3 "$HEAD/.optlab/gen_l1.py" "$W/${a}w2" "$(rd "$a")" --layers 10 --files 20; timing "$W/${a}w2"; done
}
seed() {
  local a
  for a in gate salt all; do
    (cd "$W/seed-$a"; B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 || { tail -100 "$OUT/seed-$a.txt"; exit 1; }
     say "seed $a: $(pick processes "$OUT/seed-$a.txt" | tail -1)"; B shutdown)
    cp -r "$W/$a.cache" "$W/${a}w2.cache"; cp -r "$W/$a.cache" "$W/diag-$a.cache"
  done
}
outputs() { # ARM WS
  (cd "$2/bazel-bin" && find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' -o -name '*.stamp' \) -type f | sort | xargs sha256sum) > "$OUT/outputs-$1.txt"
}
same() { say "outputs $1 $2: $(wc -l < "$OUT/outputs-gate$1.txt") files, $(diff "$OUT/outputs-gate$1.txt" "$OUT/outputs-$2$1.txt" | grep -c '^[<>]' || true) lines differ from gate"; }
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
diag() {
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  local a
  for a in gate all; do
    (cd "$W/diag-$a"; B build --noshow_progress -k --disk_cache="$W/diag-$a.cache" "${X[@]}" //... > "$OUT/diag-$a.txt" 2>&1 || true
     pick -E '^ *(info|warning|error) - | - [a-z_]+$' "$OUT/diag-$a.txt" | sort > "$OUT/diag-$a.findings"; B shutdown)
    say "diag $a: $(wc -l < "$OUT/diag-$a.findings") finding lines; $(pick -c 'ERROR:' "$OUT/diag-$a.txt") ERROR lines"
  done
  if diff "$OUT/diag-gate.findings" "$OUT/diag-all.findings"; then say "diag all: findings identical to gate"; else say "diag all: FINDINGS DIFFER"; fi
}
w1() {
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  FLAGS="--disk_cache={ws}.run --remote_download_outputs=all" WTIME=1 GROUPS_=+dart_analyze BUDGET=480 python3 "$F" clean-lint-1000 clean 5 gate="$W/gate" all="$W/all"
  outputs gate "$W/gate"; outputs all "$W/all"; same "" all
  local a; for a in gate all; do (cd "$W/$a" && B shutdown); done
}
w2() {
  rm -f /tmp/optlab-store-on
  FLAGS="--disk_cache={ws}.run --remote_download_outputs=all" WTIME=1 GROUPS_=+dart_analyze BUDGET=300 python3 "$F" clean-w2 clean 4 gate="$W/gatew2" salt="$W/saltw2"
  outputs gatew2 "$W/gatew2"; outputs saltw2 "$W/saltw2"; same w2 salt
  FLAGS="" WTIME=1 GROUPS_=+dart_analyze EDIT=l0/p0_1/lib/x.dart BUDGET=200 python3 "$F" api-edit-w2 api-edit 6 gate="$W/gatew2" salt="$W/saltw2"
  local a; for a in gate salt; do (cd "$W/${a}w2" && B shutdown); done
}
pick_tests() {
  { bazel query --noshow_progress 'filter("analy|worker|layout|summar|session|cache|timing|offsets", tests(//dart/private/tools/...) except attr(tags, "manual", tests(//dart/private/tools/...)))' 2>/dev/null
    bazel query --noshow_progress 'filter("analy|layout|summar|format|fix|lint", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null; } | sort -u
}
cases() { # TEST ARM: failing case lines of a test's log
  local log="$GITHUB_WORKSPACE/arm-$2/rules_dart/bazel-testlogs/${1#//}"; log="${log/://}/test.log"
  pick -E '\[E\]|^  (Expected|Actual|Which)' "$log" | sed -E 's/^[0-9:+ ~-]+//' | sort -u | head -40
}
tests() {
  cd "$GITHUB_WORKSPACE/arm-tfull/rules_dart"
  pick_tests > "$OUT/tests.list"; say "tests: $(wc -l < "$OUT/tests.list")"
  bazel test --noshow_progress -k --test_output=errors $(cat "$OUT/tests.list") > "$OUT/tests-tfull.txt" 2>&1 || true
  say "tfull: $(pick -c ' PASSED' "$OUT/tests-tfull.txt") passed, $(pick -c -E ' (FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tfull.txt") failed; $(pick -E '^Executed' "$OUT/tests-tfull.txt" | tail -1)"
  pick -E '^//.* (FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tfull.txt" | awk '{print $1}' > "$OUT/failed.list"
  pick -E '^ERROR' "$OUT/tests-tfull.txt" | head -20
  local t; for t in $(cat "$OUT/failed.list"); do cases "$t" tfull > "$OUT/cases-tfull-$(basename "$t").txt"; done
  bazel shutdown
  [ -s "$OUT/failed.list" ] || return 0
  cd "$GITHUB_WORKSPACE/arm-tbase/rules_dart"
  bazel test --noshow_progress -k --test_output=errors $(cat "$OUT/failed.list") > "$OUT/tests-tbase.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tbase.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  for t in $(cat "$OUT/failed.list"); do
    cases "$t" tbase > "$OUT/cases-tbase-$(basename "$t").txt"
    if diff "$OUT/cases-tbase-$(basename "$t").txt" "$OUT/cases-tfull-$(basename "$t").txt" > "$OUT/cases-$(basename "$t").diff"; then say "$t: same failing cases without the patches"
    else say "$t: FAILING CASES DIFFER:"; head -30 "$OUT/cases-$(basename "$t").diff" | tee -a "$GITHUB_STEP_SUMMARY"; fi
  done
  bazel shutdown
}
smoke setup
section seed seed smoke
section diag diag seed
section w1 w1 seed
section w2 w2 seed
section tests tests smoke
finish
