#!/usr/bin/env bash
set -euo pipefail
yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$ANDROID_HOME" "cmake;3.22.1" >/dev/null
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_flutter"
bazel run //tools/e2e_runner -- --workspace=e2e/android_model_red --bazel=bazel
