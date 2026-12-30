#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
[ -d e2e/run_home ] || cd rules_flutter
(cd e2e/run_home && ./run_home_test.sh)
echo "E2E_RUN_HOME_OK"
