#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
echo "HEAD=$(git rev-parse HEAD)"
echo "KVM=$([ -e /dev/kvm ] && echo yes || echo no)"
echo "ANDROID_HOME=${ANDROID_HOME:-}"
if [ -n "${ANDROID_HOME:-}" ] && [ -d "$ANDROID_HOME" ]; then
  ls -la "$ANDROID_HOME" || true
  ls -la "$ANDROID_HOME/platforms" "$ANDROID_HOME/build-tools" "$ANDROID_HOME/cmake" 2>/dev/null || true
fi
[ -d e2e/android_agp8 ] || cd rules_flutter
SDKM="$(which sdkmanager || find "${ANDROID_HOME:-/nonexistent}/cmdline-tools" -name sdkmanager -type f 2>/dev/null | head -1 || true)"
if [ -n "$SDKM" ] && [ -n "${ANDROID_HOME:-}" ]; then
  [ -d "$ANDROID_HOME/platforms/android-36" ] || (yes || true) | "$SDKM" --install "platforms;android-36" >/dev/null || true
  [ -d "$ANDROID_HOME/build-tools/36.0.0" ] || (yes || true) | "$SDKM" --install "build-tools;36.0.0" >/dev/null || true
  [ -d "$ANDROID_HOME/cmake/3.22.1" ] || (yes || true) | "$SDKM" --install "cmake;3.22.1" >/dev/null || true
fi
echo "=== unit tests ==="
bazel test --test_output=errors //flutter/private/android_model/testing:all //flutter/tests:maven_urls_test //flutter/tests:repo_metadata_test
echo "=== e2e/android_agp8 ==="
if [ -e /dev/kvm ]; then
  sudo chmod 666 /dev/kvm || true
  bazel run //tools/e2e_runner -- --workspace=e2e/android_agp8 --bazel=bazel
  echo "E2E_AGP8_FULL_OK"
else
  (cd e2e/android_agp8 && bazel build //... --worker_quit_after_build && bazel test --test_output=errors -- //:all -//:app_test)
  bazel run //tools/e2e_runner -- --workspace=e2e/android_agp8 --bazel=bazel "--command=the release copy of a library changed, which was the same as the debug copy when the pin was written"
  echo "E2E_AGP8_NO_KVM_PARTIAL_OK (//:app_test skipped: no /dev/kvm)"
fi
