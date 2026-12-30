#!/usr/bin/env bash
set -euo pipefail

cd "${GITHUB_WORKSPACE:-.}"
echo "cwd=$(pwd) head=$(git rev-parse HEAD)"

cleanup() {
  (cd rules_dart/e2e/build_hooks && bazel shutdown) >/dev/null 2>&1 || true
}
trap cleanup EXIT

cd rules_dart/e2e/build_hooks
echo "=== macOS build_hooks (all default tests + manual apple_library_test) ==="
bazel test --jobs=3 --local_resources=memory=3500 --host_jvm_args=-Xmx1000m --test_output=errors //... //:apple_library_test
