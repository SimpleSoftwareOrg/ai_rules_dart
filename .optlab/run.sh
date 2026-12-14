#!/usr/bin/env bash
# C10: `bazel coverage` of one dart_test without the Dart Development Service between collector and VM (v-nodds) on top of reading ahead (v-prefetch), and the nine patches for reference.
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
  mk a60 "$T/r-nine" 60; mk b60 "$T/r-ahead" 60; mk c60 "$HEAD" 60; same a60 b60; same b60 c60
}
pairs() { python3 "$HEAD/.optlab/abn.py" "coverage_$1" "$2" 1 "ahead=$(cov "b$1")" "nodds=$(cov "c$1")" "nine=$(cov "a$1")"; same "b$1" "c$1"; same "a$1" "c$1"; }
p60() { pairs 60 15; down a60 b60 c60; }
p600() { mk a600 "$T/r-nine" 600; mk b600 "$T/r-ahead" 600; mk c600 "$HEAD" 600; pairs 600 8; down a600 b600 c600; }
plain() { # a test without package:test
  local v; for v in b c; do gen "$T/${v}pl" "$([ $v = b ] && echo "$T/r-ahead" || echo "$HEAD")" --libraries=60 --lines=15000 > "$OUT/logs/gen-${v}pl.log" 2>&1; (cd "$T/${v}pl"; bz build --disk_cache="$T/dc" //tests:t0_test; last 2 bash -c "$(cov "${v}pl")"; find / -name 'dds_aot*' -path '*bin/snapshots*' 2>/dev/null | head -2); done
  python3 "$HEAD/.optlab/abn.py" coverage_plain_60 15 1 "ahead=$(cov bpl)" "nodds=$(cov cpl)"; same bpl cpl
}
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:test_runner_test $p:test_runner_coverage_test $p:test_runner_cleanup_test $(bazel query 'tests(//dart/tests/coverage_map_fixture/...) except attr(tags, manual, //dart/tests/coverage_map_fixture/...)' 2>/dev/null); }
smoke first
section c60 p60
section plain plain
section c600 p600
section tests checks
finish
