#!/usr/bin/env bash
# The tests that reach the shared cycle link to its part, which holds more than
# their own kernel. A test that does not reach it gets an empty file.
set -euo pipefail
cd "$BUILD_WORKSPACE_DIRECTORY"

size() { wc -c <"$1" | tr -d ' '; }

for name in fit_plain fit_base_name; do
	test -L "bazel-bin/$name.part"
	test "$(size "bazel-bin/$name.dill")" -lt "$(size "bazel-bin/$name.part")"
done
test ! -L bazel-bin/leaf_test.part
test "$(size bazel-bin/leaf_test.part)" = 0
