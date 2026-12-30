#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
BAZEL_FLAGS=(--jobs=3 --local_resources=memory=3500 --host_jvm_args=-Xmx1000m)
TMP="$(mktemp -d)"
cleanup() {
  bazel shutdown >/dev/null 2>&1 || true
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
timeout 600 bazel "${BAZEL_FLAGS[@]}" test //flutter/private/android_model/testing:model_test //flutter/tests:maven_urls_test --test_output=errors
RC_WIN_TESTS=$?
echo "RC_WIN_TESTS=$RC_WIN_TESTS"
set -e

echo "=== WINDOWS NON-ASCII local_file WITH FAILING python3 STUB ==="
mkdir -p "$TMP/bin"
cat > "$TMP/bin/python3.cmd" <<'CMD'
@echo off
echo Python was not found >&2
exit /b 9009
CMD
export PATH="$TMP/bin:$PATH"
WIN_OUT="$(cygpath -w "$TMP/rdf_ä_out" 2>/dev/null || echo "$TMP/rdf_ä_out")"
mkdir -p "$TMP/rdf_ä_out"
set +e
WIN_PY="$(command -v python)"
echo "WIN_PY=$WIN_PY"
"$WIN_PY" -c "import sys, urllib.request; print(urllib.request.pathname2url(sys.argv[1]))" "$WIN_OUT/local_file"
echo "RC_PY=$?"
set -e

echo "=== DONE ==="
