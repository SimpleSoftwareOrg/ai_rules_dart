#!/usr/bin/env bash
# E5: clean-up of uncalled, duplicate and forwarding helpers in the tools: the tools' tests stay green.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
git -C "$HEAD" diff --shortstat "$(git -C "$BASE" rev-parse HEAD)" -- rules_dart | tee -a "$SUM"
cd "$HEAD/rules_dart"
bazel test --build_tests_only //dart/private/tools/... //dart/tests/link_modules:all 2>&1 | grep -v '^\[' | tail -70 | tee -a "$SUM"
