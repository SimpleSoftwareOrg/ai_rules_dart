#!/usr/bin/env bash
# A plain `bazel test //:fit_plain` must not run the second link action that
# produces `fit_plain.whole.dill` for the `test_kernel` output group.
set -euo pipefail
cd "$BUILD_WORKSPACE_DIRECTORY"

test ! -e "bazel-bin/fit_plain.whole.dill"
test -L "bazel-bin/fit_plain.part"
