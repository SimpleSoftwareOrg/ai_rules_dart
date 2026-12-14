#!/usr/bin/env bash
# Bundle 10, E14 in pairs, with the filter that names the workspace's own packages (^//): what `bazel coverage` of one dart_test costs as the packages below it grow, main against a collector that
# answers requests for functions from the class and library objects it has already read.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
C="--instrumentation_filter=^// --instrument_test_targets=false --nocache_test_results --test_output=errors"
# One size at a time: two servers with their workers are what 16 GB hold.
both() { arm m$1 "$BASE" --libraries=$1 --lines=$(($1 * 250)) --package-test; arm e$1 "$HEAD" --libraries=$1 --lines=$(($1 * 250)) --package-test; cd "$GITHUB_WORKSPACE"; }
down() { local v; for v in m e; do (cd "$T/$v$1" && bazel shutdown) || true; done; }
cd "$GITHUB_WORKSPACE"
cov() { echo "cd $T/$1 && bazel coverage $C --test_timeout=$2 //tests:t0_test"; }
lcov() { # workspace, file: the LCOV of t0_test, which is built in a configuration of its own
  local root f; root=$(cd "$T/$1" && bazel info output_path 2>/dev/null)
  f=$(find "$root"/*/testlogs/tests/t0_test/ -name coverage.dat -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)
  [ -n "$f" ] || { echo "no LCOV below $root"; return 1; }
  cp -L "$f" "$2"; echo "$f"; [ "$(grep -c '^SF:' "$2")" -ge 20 ] || { echo "only $(grep -c '^SF:' "$2") files in it"; return 1; }
}
same() { # n
  lcov "m$1" "$T/lcov-m$1"; lcov "e$1" "$T/lcov-e$1"
  echo "n=$1: $(grep -c '^SF:' "$T/lcov-m$1") files, $(grep -c '^FN:' "$T/lcov-m$1") functions, $(wc -l < "$T/lcov-m$1") lines in main's report" | tee -a "$SUM"
  if cmp -s "$T/lcov-m$1" "$T/lcov-e$1"; then echo "n=$1: LCOV identical" | tee -a "$SUM"; else echo "n=$1: LCOV DIFFERS" | tee -a "$SUM"; diff "$T/lcov-m$1" "$T/lcov-e$1" | head -20; return 1; fi
}
size60() { need m60 e60; (cd "$T/m60"; s=$(date +%s%N); bz test --nocache_test_results //tests:t0_test; echo "the same test without coverage: $(( ($(date +%s%N)-s)/1000000 )) ms" | tee -a "$SUM"); python3 "$HEAD/.optlab/abn.py" e14_coverage_60_libraries 10 1 "main=$(cov m60 280)" "e14=$(cov e60 280)"; same 60; }
size240() { need m240 e240; python3 "$HEAD/.optlab/abn.py" e14_coverage_240_libraries 5 1 "main=$(cov m240 400)" "e14=$(cov e240 400)"; same 240; }
size600() { # once each: main may run into the limit
  need m600 e600; local v s rc
  for v in e600 m600; do s=$(date +%s%N); rc=0; bash -c "$(cov $v 600)" > "$OUT/logs/$v.log" 2>&1 || rc=$?
    echo "n=600, $v: $(( ($(date +%s%N)-s)/1000000 )) ms, exit $rc" | tee -a "$SUM"; grep -iE "coverage failed|TIMEOUT|FAILED|PASSED" "$OUT/logs/$v.log" | cut -c1-300 | head -6; done
  same 600
}
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:test_runner_test $p:test_runner_coverage_test $p:test_runner_cleanup_test $(bazel query 'tests(//dart/tests/coverage_map_fixture/...) except attr(tags, manual, //dart/tests/coverage_map_fixture/...)' 2>/dev/null); }
both 60; section "E14: coverage of one test, 60 libraries" size60; down 60
both 240; section "E14: coverage of one test, 240 libraries" size240; down 240
both 600; section "E14: coverage of one test, 600 libraries" size600; down 600
section "E14: tests" checks
sections
