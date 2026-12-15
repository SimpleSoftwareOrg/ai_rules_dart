#!/usr/bin/env bash
# D7: the clean patch (branch v-covprefetch-clean = all9 + asking the VM service ahead, no switch) against all9 (#774
# and the other eight of #377), as real code in two trees: `bazel coverage` of one test at 240 and 600 libraries, LCOV
# compared across trees; the coverage tests and the e2e/coverage checks of CI on the patched tree.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
first() {
  git -C "$HEAD" worktree add --detach "$T/r-nine" origin/optlab/L3/all9 > /dev/null
  git -C "$HEAD" worktree add --detach "$T/r-ahead" origin/optlab/L3/v-covprefetch-clean > /dev/null
  cd "$T/r-ahead/rules_dart"; bz build //dart/private/tools:all
}
pair() { # LIBS ROUNDS
  local v r; for v in nine ahead; do
    gen "$T/$v$1" "$T/r-$v" --libraries=$1 --lines=$(( $1 * 250 )) --package-test > "$OUT/logs/gen-$v$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$v$1.log"; return 1; }
    (cd "$T/$v$1"; bz build //tests:t0_test; bazel coverage --nocache_test_results --instrumentation_filter=^// //tests:t0_test > /dev/null 2>&1; cp bazel-testlogs/tests/t0_test/coverage.dat "$T/$v$1.dat")
  done
  echo "$1 libraries LCOV: all9 $(wc -l < "$T/nine$1.dat") lines, $(grep -c '^FN:' "$T/nine$1.dat") FN, $(grep -c '^BRDA:' "$T/nine$1.dat") BRDA; patched $(cmp -s "$T/nine$1.dat" "$T/ahead$1.dat" && echo identical || echo DIFFERS)" | tee -a "$SUM"
  local c="bazel coverage --nocache_test_results --instrumentation_filter=^// //tests:t0_test"
  python3 "$N" "coverage_ask_ahead_$1" "$2" 1 "all9=cd $T/nine$1 && $c" "ask_ahead=cd $T/ahead$1 && $c"
  for v in nine ahead; do (cd "$T/$v$1"; bazel shutdown); done
}
p240() { pair 240 10; }
p600() { pair 600 6; }
checks() {
  cd "$T/r-ahead/rules_dart"
  tests //dart/private/tools:test_runner_coverage_test //dart/private/tools:coverage_map_expand_test //dart/tests:coverage_map_on_test //dart/tests:coverage_map_off_test //dart/tests/coverage_map_fixture:all
  bazel shutdown
}
e2e() { # the coverage steps of dart-ci.yaml
  cd "$T/r-ahead/rules_dart/e2e/coverage"
  bz coverage --combined_report=lcov --instrumentation_filter='^//' --instrument_test_targets=false //...
  local report; report="$(mktemp)"; cp bazel-out/_coverage/_coverage_report.dat "$report"
  bz run //:lcov_check -- "$report"; bz test --test_output=errors //...; grep '^Executed' "$LAST" | tee -a "$SUM"
  bazel shutdown; cd "$T/r-ahead/rules_dart"
  bz coverage --combined_report=lcov --instrumentation_filter='^//dart[/:]' --instrument_test_targets=false //dart/runfiles/...
  cp bazel-out/_coverage/_coverage_report.dat "$T/ruleset.dat"; bazel shutdown
  cd "$T/r-ahead/rules_dart/e2e/coverage"; bz run //:lcov_check_ruleset -- "$T/ruleset.dat"; echo "e2e/coverage checks passed" | tee -a "$SUM"
}
smoke first
section p240 p240
section p600 p600
section tests checks
section e2e e2e
finish
