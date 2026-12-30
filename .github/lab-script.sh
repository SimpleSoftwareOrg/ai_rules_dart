#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
echo "HEAD=$(git rev-parse HEAD)"
[ -d e2e/android_model_red ] || cd rules_flutter
SDKM="$(which sdkmanager || find "${ANDROID_HOME:-/nonexistent}/cmdline-tools" -name sdkmanager -type f 2>/dev/null | head -1 || true)"
if [ -n "$SDKM" ] && [ -n "${ANDROID_HOME:-}" ]; then
  [ -d "$ANDROID_HOME/platforms/android-36" ] || (yes || true) | "$SDKM" --install "platforms;android-36" >/dev/null || true
  [ -d "$ANDROID_HOME/build-tools/36.0.0" ] || (yes || true) | "$SDKM" --install "build-tools;36.0.0" >/dev/null || true
  [ -d "$ANDROID_HOME/cmake/3.22.1" ] || (yes || true) | "$SDKM" --install "cmake;3.22.1" >/dev/null || true
fi
echo "=== e2e/android_model_red ==="
bazel run //tools/e2e_runner -- --workspace=e2e/android_model_red --bazel=bazel
echo "E2E_MODEL_RED_OK"
