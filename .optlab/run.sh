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
# 4. Coverage of one widget test: its own package (6 files), then all 24 packages. The runner differs in the collection only.
for v in a b; do
  mkdir -p "$T/d_$v"; cp "$HEAD/.optlab/dump.sh" "$T/d_$v/"; cd "$T/ws_$v"
  bazel test //packages/pkg23:a_test --nocache_test_results --spawn_strategy=local --run_under="$T/d_$v/dump.sh" 2>&1 | tail -4
  for c in own all; do
    { sed '$d' "$T/d_$v/replay.sh"; echo "export COVERAGE_OUTPUT_FILE=$T/d_$v/$c.lcov"
      [ $c = all ] && printf 'export FLUTTER_TEST_COVERAGE_LIBRARIES="%s"\n' "$(seq -f 'package:pkg%g/' 0 23)"; tail -1 "$T/d_$v/replay.sh"; } > "$T/d_$v/$c.sh"
  done
done
cd "$GITHUB_WORKSPACE"
for c in own all; do
  python3 "$AB" --name "one_test_coverage_$c" --pairs 20 --warmup 1 --a "env -i PATH=$PATH bash $T/d_a/$c.sh" --b "env -i PATH=$PATH bash $T/d_b/$c.sh"
  say "$c: $(grep -c ^SF "$T/d_a/$c.lcov") files and $(grep -c ^DA "$T/d_a/$c.lcov") lines in A, $(grep -c ^SF "$T/d_b/$c.lcov") and $(grep -c ^DA "$T/d_b/$c.lcov") in B"
  cmp "$T/d_a/$c.lcov" "$T/d_b/$c.lcov" && say "$c: LCOV identical" || diff "$T/d_a/$c.lcov" "$T/d_b/$c.lcov" | head -20 || true
done
for w in a b; do (cd "$T/ws_$w" && bazel shutdown); done
# 5. Covering tests.
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/private/tools:all --test_tag_filters=-manual --build_tests_only --keep_going 2>&1 | tail -60
