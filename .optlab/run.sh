#!/usr/bin/env bash
set -euo pipefail
OUT="$GITHUB_WORKSPACE/optlab-out"; WS="$RUNNER_TEMP/ws"; L="python3 $HEAD/.optlab/logs.py"
python3 "$HEAD/.optlab/gen.py" "$WS" "$HEAD" --packages 24 --files 5
cd "$WS"
B() { # title, then command: profile + exec log
  local t="$1"; shift; local c="$1"; shift
  local s; s=$(date +%s.%N)
  bazel "$c" "$@" --profile="$OUT/$t.profile.gz" --noslim_profile --execution_log_json_file="$RUNNER_TEMP/$t.json" 2>&1 | tail -15
  echo "**$t** wall $(echo "$(date +%s.%N) - $s" | bc) s" | tee -a "$GITHUB_STEP_SUMMARY"
  $L "$t" "$OUT/$t.profile.gz" "$RUNNER_TEMP/$t.json"
}
bazel build --nobuild //... 2>&1 | tail -15
bazel build --nobuild -c dbg //app:app 2>&1 | tail -3
bazel build --nobuild -c opt //app:app //app:web 2>&1 | tail -3
B tests_clean test //packages/...
B tests_noop test //packages/...
sed -i 's/var t = 1;/var t = 100;/' packages/pkg0/lib/src/f0.dart
B tests_leaf_edit test //packages/...
sed -i "s/'renders'/'renders it'/" packages/pkg23/test/a_test.dart
B tests_test_edit test //packages/...
B app_dbg_clean build -c dbg //app:app
sed -i 's/var t = 1;/var t = 101;/' packages/pkg23/lib/src/f0.dart
B app_dbg_edit build -c dbg //app:app
B app_opt_clean build -c opt //app:app
B web_opt_clean build -c opt //app:web
sed -i 's/var t = 101;/var t = 102;/' packages/pkg23/lib/src/f0.dart
B app_opt_edit build -c opt //app:app
B web_opt_edit build -c opt //app:web
cp "$RUNNER_TEMP"/tests_clean.json "$OUT/" ; gzip "$OUT/tests_clean.json"
bazel shutdown
