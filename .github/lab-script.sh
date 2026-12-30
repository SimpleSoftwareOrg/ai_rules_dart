#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
[ -d e2e/android_model_red ] || cd rules_flutter
SDKM="$(which sdkmanager || find "$ANDROID_HOME/cmdline-tools" -name sdkmanager -type f 2>/dev/null | head -1 || true)"
if [ -n "$SDKM" ] && [ ! -d "$ANDROID_HOME/cmake/3.22.1" ]; then
  (yes || true) | "$SDKM" --install "cmake;3.22.1" >/dev/null
fi
bazel run //tools/e2e_runner -- --workspace=e2e/android_model_red --bazel=bazel
echo "E2E_MODEL_RED_OK"
