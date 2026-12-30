#!/usr/bin/env bash
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_flutter/e2e/android_model_red"
bazel run //private_maven:check
