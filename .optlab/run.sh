#!/usr/bin/env bash
# The tests of the iOS integration test rule and runner (Starlark and Dart, with the runner's lint baseline) on the proposal: .app directory instead of .ipa, installed as a writable clone.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out"
unit() { cd "$HEAD/rules_flutter"; local rc=0; bazel --output_base="$RUNNER_TEMP/ob" test --color=no --curses=no --test_output=errors --build_tests_only //flutter/tests:ios_integration_test_test //flutter/private/tools:all > "$OUT/unit.log" 2>&1 || rc=$?; grep -vE "baselined|^   info - " "$OUT/unit.log" | tail -150; for f in bazel-testlogs/flutter/private/tools/flutter_integration_test_ios_test/test.log; do echo "## $f"; grep -vE "^\s*$" "$f" | grep -iE -B3 -A25 "fail|error|expected" | head -150; done; return "$rc"; }
section unit unit
finish
