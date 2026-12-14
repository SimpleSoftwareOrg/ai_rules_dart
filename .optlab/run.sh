#!/usr/bin/env bash
# H30: the coverage collection waits for the first connection to the tester's VM service; open it while the suite loads.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; L="$HEAD/.optlab"; S="$GITHUB_STEP_SUMMARY"; W="$T/ws"
. "$L/sections.sh"
replay() { echo "env -i PATH=$PATH HOME=$HOME COVERAGE_OUTPUT_FILE=$T/$2.lcov OPTLAB_COV=$2 bash $T/$1/replay.sh"; } # PACKAGE VARIANT

dump() { # PACKAGE: the exact command of its test, as a script
  mkdir -p "$T/$1"; cp "$L/dump.sh" "$T/$1/"; cd "$W"
  last 4 bazel test "//packages/$1:a_test" --nocache_test_results --spawn_strategy=local --run_under="bash $T/$1/dump.sh"
  test -s "$T/$1/replay.sh"
}
same() { # PACKAGE TIMES VARIANT: its LCOV beside the one of the collection that connects after the tests
  local v i
  for ((i = 0; i < $2; i++)); do for v in ws $3; do rm -f "$T/$v.lcov"; bash -c "$(replay "$1" $v)" > "$T/run.txt" 2>&1 || { cat "$T/run.txt"; return 1; }; done
    cmp "$T/ws.lcov" "$T/$3.lcov" || { diff "$T/ws.lcov" "$T/$3.lcov" | head -40; return 1; }; done
  echo "$1: LCOV of $3 identical in $2 rounds: $(grep -c '^SF:' "$T/ws.lcov") files, $(grep -c '^DA:' "$T/ws.lcov") lines" | tee -a "$S"
}
check() {
  python3 "$L/gen.py" "$W" "$HEAD" --packages 24 --files 5
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  dump pkg0; same pkg0 1 early; python3 "$L/marks.py" 1 "$(replay pkg0 early | sed 's/^env -i /&OPTLAB_MARKS=1 /')"
}
prepare() { dump pkg23; same pkg23 5 early; }
http_same() { same pkg23 5 http; }
phases() {
  local v; for v in ws early http; do
    echo "== coverage of one widget test, $v" | tee -a "$S"; python3 "$L/marks.py" 20 "$(replay pkg23 $v | sed 's/^env -i /&OPTLAB_MARKS=1 /')" | tee -a "$S"
  done
}
one() {
  python3 "$AB" --name one_coverage_test_early --pairs 20 --warmup 1 --a "$(replay pkg23 ws)" --b "$(replay pkg23 early)"
}
one_http() {
  python3 "$AB" --name one_coverage_test_http --pairs 20 --warmup 1 --a "$(replay pkg23 ws)" --b "$(replay pkg23 http)"
}
one_cpu() { python3 "$AB" --name one_coverage_test_early_on_one_cpu --pairs 12 --warmup 1 --a "taskset -c 1 $(replay pkg23 ws)" --b "taskset -c 1 $(replay pkg23 early)"; }
suite() { # VARIANT
  (cd "$W"; last 3 bazel coverage //packages/... --test_env=OPTLAB_COV=ws)
  python3 "$AB" --name "bazel_coverage_24_tests_$1" --pairs 10 --warmup 1 \
    --a "cd $W && bazel coverage //packages/... --nocache_test_results --test_env=OPTLAB_COV=ws" --b "cd $W && bazel coverage //packages/... --nocache_test_results --test_env=OPTLAB_COV=$1"
}
suite_early() { suite early; }
suite_http() { suite http; }
# What a coverage run builds again after a test run of the same tree, and then its first tests.
after_test() {
  cd "$W"; last 1 bazel test //packages/... --test_env=OPTLAB_COV=ws
  last 1 bazel coverage //packages/... --test_env=OPTLAB_COV=ws --profile="$T/c.gz" --execution_log_json_file="$T/c.json"
  python3 "$L/logs.py" "first bazel coverage after bazel test, 24 tests" "$T/c.gz" "$T/c.json" | head -30
}
covering() {
  cd "$HEAD/rules_flutter"
  last 8 bazel test --output_groups=-dart_analyze,-dart_format //flutter/private/tools:flutter_test_runner_test
}
smoke check
section prepare prepare
section phases phases prepare
section one one prepare
section one_cpu one_cpu prepare
section after_test after_test prepare
section suite_early suite_early prepare
section covering covering
section http_same http_same prepare
section one_http one_http http_same
section suite_http suite_http http_same
finish
