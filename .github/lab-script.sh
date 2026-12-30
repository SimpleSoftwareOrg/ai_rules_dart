#!/usr/bin/env bash
set -euo pipefail
[ -d rules_flutter ] && cd rules_flutter

echo "=== WIN python3 / python resolution and pathname2url ==="
which python3 || true
which python || true
python3 --version || true
python --version || true
python3 -c 'import urllib.request; print("PY3_URL=" + urllib.request.pathname2url("C:/tmp/rdf_\u00e4_out/local_file"))' || true

echo "=== WIN unit tests ==="
set +e
bazel test //flutter/tests:maven_urls_test //flutter/private/android_model/testing:model_test //flutter/private/android_model/testing:pin_check_test --test_output=errors 2>&1 | tail -n 35
echo "RC_WIN_TEST=${PIPESTATUS[0]}"
set -e

echo "=== WIN non-ASCII output_user_root ==="
OUTROOT="C:/tmp/rdf_ä_out_1959"
mkdir -p "$OUTROOT" || true
set +e
(cd e2e/android_model_red && bazel --output_user_root="$OUTROOT" build --repository_cache= @am_file_182590ef9d476abe_ok//:jar) 2>&1 | tail -n 25
echo "RC_WIN_NONASCII=${PIPESTATUS[0]}"
set -e
echo "=== DONE_WIN ==="
