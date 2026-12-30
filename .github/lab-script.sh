#!/usr/bin/env bash
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_flutter"
bazel run //tools/e2e_runner -- --workspace=e2e/android_model_red --bazel=bazel
