#!/usr/bin/env bash
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_flutter"
cleanup() {
  bazel shutdown >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "=== rules_flutter tests touching rules_dart part/ABI/coverage ==="
bazel test --test_output=errors \
  //flutter/tests:shared_test_part_test \
  //flutter/tests:prebuilt_tools_test \
  //flutter/tests:flutter_test_coverage_test

echo "=== version_skew check ==="
cd "$ROOT"
if [ -n "${GH_TOKEN:-}" ] && [ -x .github/scripts/version_skew.sh ]; then
  bash .github/scripts/version_skew.sh
else
  echo "GH_TOKEN not set; skipping version_skew.sh"
fi
echo "UBUNTU_SKEW_OK"
