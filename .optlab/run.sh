#!/usr/bin/env bash
# C4: what is left of `bazel coverage` of one dart_test after #774, by phase; and asking the VM for all objects of the report at once (v-prefetch) against one after the other (all9).
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=500
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; C="--instrumentation_filter=^// --instrument_test_targets=false --nocache_test_results"
cov() { echo "cd $T/$1 && bazel coverage $C --test_output=errors --test_timeout=200 //tests:t0_test"; }
mk() { gen "$T/$1" "$2" --libraries="$3" --lines=$(($3 * 250)) --package-test > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }; (cd "$T/$1"; bz build --disk_cache="$T/dc" //tests:t0_test; last 2 bash -c "$(cov "$1")"); }
down() { local v; for v in "$@"; do (cd "$T/$v" && bazel shutdown); done; }
lcov() { local r f; r=$(cd "$T/$1" && bazel info output_path 2>/dev/null); f=$(find "$r"/*/testlogs/tests/t0_test/ -name coverage.dat -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-); cat "$f" > "$T/lcov-$1"; [ "$(grep -c '^SF:' "$T/lcov-$1")" -ge 5 ] || { echo "too few files in the LCOV of $1"; return 1; }; }
same() { lcov "$1"; lcov "$2"; echo "$1 $2: $(grep -c '^SF:' "$T/lcov-$1") files, $(grep -c '^FN:' "$T/lcov-$1") functions, $(wc -l < "$T/lcov-$1") lines"; cmp "$T/lcov-$1" "$T/lcov-$2" && echo "LCOV of $1 and $2 identical" | tee -a "$SUM"; }
first() {
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/logs/apt.log" 2>&1 || true; sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  git -C "$HEAD" worktree add --detach "$T/r-nine" origin/optlab/L3/all9 > /dev/null; git -C "$HEAD" worktree add --detach "$T/r-ahead" origin/optlab/L3/v-prefetch > /dev/null
  mk a60 "$T/r-nine" 60; mk b60 "$T/r-ahead" 60; same a60 b60
}
pairs() { python3 "$HEAD/.optlab/abn.py" "coverage_$1" "$2" 1 "nine=$(cov "a$1")" "ahead=$(cov "b$1")"; same "a$1" "b$1"; }
p60() { pairs 60 12; down a60 b60; }
p240() { mk a240 "$T/r-nine" 240; mk b240 "$T/r-ahead" 240; pairs 240 12; down a240 b240; }
p600() { mk a600 "$T/r-nine" 600; mk b600 "$T/r-ahead" 600; pairs 600 10; down a600 b600; }
phases() { # the lab's branch prints the moments of a collection; with and without reading ahead
  local i; mk h600 "$HEAD" 600; cd "$T/h600"
  for i in 1 2 3; do bazel coverage $C --test_output=all --test_timeout=200 //tests:t0_test 2>&1 | grep -E "COVTIME|PASSED|FAILED" | cut -c1-400; echo; done
  perf record -q -a -F 999 -g -o "$T/cov.data" -- bazel coverage $C --test_timeout=200 //tests:t0_test > /dev/null 2>&1 || true
  perf report -i "$T/cov.data" --no-children -g none --percent-limit 0.8 --stdio -F overhead,comm,dso 2>/dev/null | grep -v '^#' | grep -v '^$' | head -20
  perf report -i "$T/cov.data" --no-children -g none --percent-limit 0.6 --stdio -F overhead,comm,dso,symbol 2>/dev/null | grep -v '^#' | grep -v '^$' | cut -c1-150 | head -50
}
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:test_runner_test $p:test_runner_coverage_test $p:test_runner_cleanup_test $(bazel query 'tests(//dart/tests/coverage_map_fixture/...) except attr(tags, manual, //dart/tests/coverage_map_fixture/...)' 2>/dev/null); }
smoke first
section c60 p60
section c240 p240
section c600 p600
section phases phases
section tests checks
finish
