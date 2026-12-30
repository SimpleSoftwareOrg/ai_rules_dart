#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
STARTUP_FLAGS=(--host_jvm_args=-Xmx1000m)
CMD_FLAGS=(--jobs=3 --local_resources=memory=3500)
TMP="$(mktemp -d)"
cleanup() {
  bazel "${STARTUP_FLAGS[@]}" shutdown >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "=== WINDOWS PYTHON CHECK ==="
command -v python || echo "no python"
command -v python3 || echo "no python3"
python --version 2>&1 || true
python3 --version 2>&1 || true

echo "=== WINDOWS UNIT TESTS ==="
set +e
timeout 600 bazel "${STARTUP_FLAGS[@]}" test "${CMD_FLAGS[@]}" //flutter/private/android_model/testing:model_test //flutter/tests:maven_urls_test --test_output=errors
RC_WIN_TESTS=$?
echo "RC_WIN_TESTS=$RC_WIN_TESTS"
set -e

echo "=== DONE ==="
