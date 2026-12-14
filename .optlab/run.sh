#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; L="python3 $HEAD/.optlab/logs.py"; S="$GITHUB_STEP_SUMMARY"
say() { echo "$*" | tee -a "$S"; }
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 24 --files 5
  cd "$T/ws_$v"
  bazel build //packages/... --profile="$OUT/tests_$v.profile.gz" --noslim_profile --execution_log_json_file="$T/tests_$v.json" 2>&1 | tail -15
  $L "build of 24 tests, $v" "$OUT/tests_$v.profile.gz" "$T/tests_$v.json"
done
# 1. The same bytes.
n=0; for i in $(seq 0 23); do d=packages/pkg$i/a_test_flutter_assets; diff -r "$T/ws_a/bazel-bin/$d" "$T/ws_b/bazel-bin/$d" && n=$((n + 1)); done
say "asset trees identical in base and head: $n of 24; files in one: $(cd "$T/ws_b/bazel-bin/packages/pkg0/a_test_flutter_assets" && find . -type f | tr '\n' ' ')"
# 2. One action outside Bazel, and what the tool says it spends its time on.
for v in a b; do
  cd "$T/ws_$v"; mkdir -p "$T/r_$v"; chmod -R u+w bazel-bin/packages/pkg23/a_test_flutter_assets; rm -rf bazel-bin/packages/pkg23/a_test_flutter_assets
  bazel build -s --spawn_strategy=local //packages/pkg23:a_test > "$T/s_$v.log" 2>&1 || { tail -50 "$T/s_$v.log"; exit 1; }
  python3 "$HEAD/.optlab/replay.py" "$T/s_$v.log" FlutterAssets "$T/r_$v" one
  echo "== verbose, $v"; bash "$T/r_$v/one.sh" --verbose 2>&1 | cut -c1-260 | tail -40
done
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name one_assets_action_outside_bazel --pairs 20 --warmup 2 --a "bash $T/r_a/one.sh" --b "bash $T/r_b/one.sh"
diff -r "$T/r_a/one.out" "$T/r_b/one.out" && say "replayed trees identical"
# 3. The 24 actions again, through Bazel.
again() { echo "cd $T/ws_$1 && chmod -R u+w bazel-bin/packages/*/a_test_flutter_assets && rm -rf bazel-bin/packages/*/a_test_flutter_assets"; }
python3 "$AB" --name rebuild_24_asset_trees --pairs 10 --warmup 1 --prep-a "$(again a)" --prep-b "$(again b)" \
  --a "cd $T/ws_a && bazel build //packages/..." --b "cd $T/ws_b && bazel build //packages/..."
# 4. The share of the shader compiler in an application's and a web application's bundle (unchanged rules).
cd "$T/ws_a"
bazel build -c opt -s --spawn_strategy=local //app:app > "$T/app.log" 2>&1 || { tail -30 "$T/app.log"; exit 1; }
python3 "$HEAD/.optlab/replay.py" "$T/app.log" FlutterAssets "$T/r_a" app && { echo "== verbose, release app"; bash "$T/r_a/app.sh" --verbose 2>&1 | cut -c1-220 | tail -30; }
bazel build -c dbg -s --spawn_strategy=local //app:app > "$T/appd.log" 2>&1 || { tail -30 "$T/appd.log"; exit 1; }
python3 "$HEAD/.optlab/replay.py" "$T/appd.log" FlutterAssets "$T/r_a" appd && { echo "== verbose, debug app"; bash "$T/r_a/appd.sh" --verbose 2>&1 | cut -c1-220 | tail -30; }
bazel build -c opt -s --spawn_strategy=local //app:web > "$T/web.log" 2>&1 || { tail -30 "$T/web.log"; exit 1; }
python3 "$HEAD/.optlab/replay.py" "$T/web.log" FlutterWebBundle "$T/r_a" web && {
  echo "== verbose, release web bundle"; (time bash "$T/r_a/web.sh" --verbose) 2>&1 | cut -c1-220 | tail -60
  find "$T/r_a/web.out" -type f -size +200k -printf '%s %P\n' 2>/dev/null | sort -rn | head -20
  for i in 1 2 3 4 5; do (time bash "$T/r_a/web.sh") 2>&1 | grep real; done; }
for w in a b; do (cd "$T/ws_$w" && bazel test //packages/pkg0:all //packages/pkg23:all 2>&1 | tail -4; bazel shutdown); done
# 5. Covering tests.
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:test_assets_flag_test //flutter/tests:action_inputs_test //flutter/tests/corpus/... //flutter/tests/dart_asset_fixture/... --keep_going 2>&1 | tail -40
