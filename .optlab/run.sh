#!/usr/bin/env bash
# The tests of the iOS integration test rule and runner (Starlark and Dart, with the runner's lint baseline) on the proposal: .app directory instead of .ipa, installed as a writable clone.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out"
unit() { cd "$HEAD/rules_flutter"; last 100 bazel --output_base="$RUNNER_TEMP/ob" test --color=no --curses=no --test_output=errors --build_tests_only //flutter/tests:ios_integration_test_test //flutter/private/tools:all; }
section unit unit
finish
