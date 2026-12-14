#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; S="$GITHUB_STEP_SUMMARY"; M="python3 $HEAD/.optlab/marks.py"
python3 "$HEAD/.optlab/gen.py" "$T/ws" "$HEAD" --packages 24 --files 5
mkdir -p "$T/d"; cp "$HEAD/.optlab/dump.sh" "$T/d/"; cd "$T/ws"
bazel test //packages/... 2>&1 | tail -3
bazel test //packages/pkg23:a_test --nocache_test_results --spawn_strategy=local --run_under="$T/d/dump.sh" 2>&1 | tail -4
R="env -i PATH=$PATH OPTLAB_MARKS=1"; C="$R COVERAGE_OUTPUT_FILE=$T/d/own.lcov"
echo "== one widget test" | tee -a "$S"; $M 20 "$R bash $T/d/replay.sh" | tee -a "$S"
echo "== the same, killed after its last result" | tee -a "$S"; $M 20 "$R OPTLAB_KILL=1 bash $T/d/replay.sh" | tee -a "$S"
echo "== the same with coverage" | tee -a "$S"; $M 20 "$C bash $T/d/replay.sh" | tee -a "$S"
echo "== coverage, killed after its last result" | tee -a "$S"; $M 20 "$C OPTLAB_KILL=1 bash $T/d/replay.sh" | tee -a "$S"
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name one_test_kill --pairs 20 --warmup 1 --a "env -i PATH=$PATH bash $T/d/replay.sh" --b "env -i PATH=$PATH OPTLAB_KILL=1 bash $T/d/replay.sh"
python3 "$AB" --name one_coverage_test_kill --pairs 20 --warmup 1 --a "env -i PATH=$PATH COVERAGE_OUTPUT_FILE=$T/d/own.lcov bash $T/d/replay.sh" --b "env -i PATH=$PATH COVERAGE_OUTPUT_FILE=$T/d/own.lcov OPTLAB_KILL=1 bash $T/d/replay.sh"
python3 "$AB" --name bazel_test_24_tests_kill --pairs 10 --warmup 1 \
  --a "cd $T/ws && bazel test //packages/... --nocache_test_results --test_env=OPTLAB_X=1" --b "cd $T/ws && bazel test //packages/... --nocache_test_results --test_env=OPTLAB_KILL=1"
python3 "$AB" --name bazel_coverage_24_tests_kill --pairs 8 --warmup 1 \
  --a "cd $T/ws && bazel coverage //packages/... --nocache_test_results --test_env=OPTLAB_X=1" --b "cd $T/ws && bazel coverage //packages/... --nocache_test_results --test_env=OPTLAB_KILL=1"
# What Bazel adds to a coverage run.
cd "$T/ws"; bazel coverage //packages/... --nocache_test_results --profile="$GITHUB_WORKSPACE/optlab-out/cov.profile.gz" --noslim_profile 2>&1 | tail -3
python3 "$HEAD/.optlab/logs.py" "coverage of 24 tests" "$GITHUB_WORKSPACE/optlab-out/cov.profile.gz" | head -30
bazel shutdown
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/private/tools:flutter_test_runner_test 2>&1 | tail -5
