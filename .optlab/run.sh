#!/usr/bin/env bash
# L2: the test suite of rules_dart with the test modules registered by an aspect on the deps of tests (no transition of dart_test).
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
cd "$HEAD/rules_dart"
timeout 1300 bazel test --noshow_progress --keep_going --test_output=errors -- //dart/tests/... //dart/pub/... //dart/private/tools:test_runner_test $(bazel query --noshow_progress "attr(tags, manual, tests(//dart/tests/... + //dart/pub/...))" 2>/dev/null | sed "s/^/-/") > "$OUT/suite.log" 2>&1 || say "exit $?"
grep -E '^(//|ERROR|Executed|INFO: (Elapsed|[0-9]+ proc))' "$OUT/suite.log" | grep -vE ' PASSED in ' | cut -c1-300 | head -80 | tee -a "$GITHUB_STEP_SUMMARY"
grep -nE 'Test output for|^In test|Expected|expected|^FAIL:' "$OUT/suite.log" | cut -c1-420 | head -90
