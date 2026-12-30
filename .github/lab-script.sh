#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
echo "HEAD=$(git rev-parse HEAD)"
[ -d e2e/run_home ] || cd rules_flutter
echo "=== e2e/run_home ==="
(cd e2e/run_home && ./run_home_test.sh)
echo "E2E_RUN_HOME_OK"
