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
same() { # PACKAGE TIMES
  local v i
  for ((i = 0; i < $2; i++)); do for v in ws early http; do rm -f "$T/$v.lcov"; bash -c "$(replay "$1" $v)" > "$T/run.txt" 2>&1 || { cat "$T/run.txt"; return 1; }; done
    cmp "$T/ws.lcov" "$T/early.lcov"; cmp "$T/ws.lcov" "$T/http.lcov"; done
  echo "$1: LCOV of the three variants identical in $2 rounds: $(grep -c '^SF:' "$T/ws.lcov") files, $(grep -c '^DA:' "$T/ws.lcov") lines" | tee -a "$S"
}
check() {
  python3 "$L/gen.py" "$W" "$HEAD" --packages 24 --files 5
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  dump pkg0; same pkg0 1; python3 "$L/marks.py" 1 "$(replay pkg0 early | sed 's/^env -i /&OPTLAB_MARKS=1 /')"
}
prepare() { dump pkg23; same pkg23 5; }
phases() {
  local v; for v in ws early http; do
    echo "== coverage of one widget test, $v" | tee -a "$S"; python3 "$L/marks.py" 20 "$(replay pkg23 $v | sed 's/^env -i /&OPTLAB_MARKS=1 /')" | tee -a "$S"
  done
}
one() {
  python3 "$AB" --name one_coverage_test_early --pairs 20 --warmup 1 --a "$(replay pkg23 ws)" --b "$(replay pkg23 early)"
  python3 "$AB" --name one_coverage_test_http --pairs 20 --warmup 1 --a "$(replay pkg23 ws)" --b "$(replay pkg23 http)"
}
one_cpu() { python3 "$AB" --name one_coverage_test_early_on_one_cpu --pairs 12 --warmup 1 --a "taskset -c 1 $(replay pkg23 ws)" --b "taskset -c 1 $(replay pkg23 early)"; }
suite() {
  local v; cd "$W"; last 3 bazel coverage //packages/... --test_env=OPTLAB_COV=ws; cd "$GITHUB_WORKSPACE"
  for v in early http; do
    python3 "$AB" --name "bazel_coverage_24_tests_$v" --pairs 10 --warmup 1 \
      --a "cd $W && bazel coverage //packages/... --nocache_test_results --test_env=OPTLAB_COV=ws" --b "cd $W && bazel coverage //packages/... --nocache_test_results --test_env=OPTLAB_COV=$v"
  done
}
covering() {
  (cd "$W" && bazel shutdown); cd "$HEAD/rules_flutter"
  last 8 bazel test --output_groups=-dart_analyze,-dart_format //flutter/private/tools:flutter_test_runner_test
}
smoke check
section prepare prepare
section phases phases prepare
section one one prepare
section one_cpu one_cpu prepare
section suite suite
section covering covering
finish
