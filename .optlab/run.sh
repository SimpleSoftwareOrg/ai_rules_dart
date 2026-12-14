#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; S="$GITHUB_STEP_SUMMARY"
say() { echo "$*" | tee -a "$S"; }
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 24 --files 5
  cd "$T/ws_$v"; mkdir -p "$T/r_$v"
  bazel build -c opt -s --spawn_strategy=local //app:app //app:web > "$T/s_$v.log" 2>&1 || { tail -50 "$T/s_$v.log"; exit 1; }
  python3 "$HEAD/.optlab/replay.py" "$T/s_$v.log" FlutterKernelCompile "$T/r_$v" kernel --verbatim | tee "$T/r_$v/kernel.txt"
done
# 1. The same kernel.
dill() { awk '{print $2 "/" $3}' "$T/r_$1/kernel.txt"; }
same() { cmp "$(dill a)" "$(dill b)" && say "$1: release kernel identical, $(stat -Lc %s "$(dill a)") bytes"; }
same "through Bazel"
cd "$GITHUB_WORKSPACE"
# 2. The guard alone, on the manifest of the real compile, with a compiler that does nothing.
for v in a b; do
  cd "$(cd "$T/ws_$v" && bazel info -c opt execution_root)"
  for t in web_guard kernel_filter; do
    read -r tool m <<< "$(grep -oE "[^ ']*$t[^ ']* --declared-inputs [^ ']+" "$T/s_$v.log" | head -1 | awk '{print $1, $3}')"
    say "$v: $t, $(grep -c '\.dart$' "$m") sources, $(stat -Lc %s "$tool") bytes of tool"
    echo "cd $PWD; $tool --declared-inputs $m -- /bin/true --multi-root=. > $T/r_$v/$t.log 2>&1; true" > "$T/r_$v/$t.sh"
    bash "$T/r_$v/$t.sh"; head -c 600 "$T/r_$v/$t.log"
  done
done
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name web_guard_alone --pairs 20 --warmup 2 --a "bash $T/r_a/web_guard.sh" --b "bash $T/r_b/web_guard.sh"
python3 "$AB" --name kernel_filter_alone --pairs 20 --warmup 2 --a "bash $T/r_a/kernel_filter.sh" --b "bash $T/r_b/kernel_filter.sh"
# 3. The whole FlutterKernelCompile action, outside Bazel.
python3 "$AB" --name kernel_compile_action --pairs 10 --warmup 1 --a "bash $T/r_a/kernel.sh" --b "bash $T/r_b/kernel.sh"
same "replayed"
for w in a b; do (cd "$T/ws_$w" && bazel shutdown); done
# 4. Covering tests.
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/private/tools:all --test_tag_filters=-manual --build_tests_only --keep_going 2>&1 | tail -60
