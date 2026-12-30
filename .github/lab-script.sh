#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
[ -d e2e/run_home ] || cd rules_flutter
bazel run //tools/e2e_runner -- --workspace=e2e/run_home --bazel=bazel
echo "E2E_RUN_HOME_OK"
