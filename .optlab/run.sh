#!/usr/bin/env bash
# The covering suite of the one-module-graph patch, and the examples that build a debug app and tests.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
check() { cd "$HEAD/rules_flutter"; last 1 bazel build --nobuild //flutter/tests/corpus/...; }
load() { cd "$HEAD/rules_flutter"; last 40 bazel build --nobuild --keep_going //...; }
suite() { cd "$HEAD/rules_flutter"; last 100 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going --test_output=errors; }
example() { cd "$HEAD/rules_flutter/e2e/linux_example"; last 60 bazel test --keep_going //... ; }
smoke check
section load load
section suite suite
section example example
finish
