#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; N=24
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages $N --files 5
  mkdir -p "$T/d_$v"; cp "$HEAD/.optlab/dump.sh" "$T/d_$v/"
  cd "$T/ws_$v"
  bazel test //packages/... 2>&1 | tail -5
  bazel test //packages/pkg23:a_test --nocache_test_results --spawn_strategy=local --run_under="$T/d_$v/dump.sh" 2>&1 | tail -4
  env -i PATH="$PATH" bash "$T/d_$v/replay.sh" 2>&1 | tail -30
done
echo "kernels:"; find -L "$T"/ws_b/bazel-bin/packages/pkg23/a_test.runfiles -name '*.dill' -printf '%s %P\n' | tee -a "$GITHUB_STEP_SUMMARY"
df -T "$T" | tail -1
A="env -i PATH=$PATH bash $T/d_a/replay.sh"; B="env -i PATH=$PATH bash $T/d_b/replay.sh"; P="env -i PATH=$PATH OPTLAB_NO_PROFILING=1 bash $T/d_b/replay.sh"
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name one_test_runner_io --pairs 20 --warmup 2 --a "$A" --b "$B"
python3 "$AB" --name one_test_no_profiling --pairs 20 --warmup 1 --a "$B" --b "$P"
for v in a b; do strace -f -T -e trace=fsync,fdatasync -o "$T/st_$v" env -i PATH="$PATH" bash "$T/d_$v/replay.sh" >/dev/null 2>&1 || true; echo "fsync $v:"; grep sync "$T/st_$v" || true; done
# Coverage: the same test asked for its own package (6 files) and for 24 packages (144 files).
for v in a b; do
  echo "export COVERAGE_OUTPUT_FILE=$T/d_$v/own.lcov FLUTTER_TEST_COVERAGE_LIBRARIES=package:pkg23/; exec bash $T/d_$v/replay.sh" > "$T/d_$v/own.sh"
  echo "export COVERAGE_OUTPUT_FILE=$T/d_$v/all.lcov FLUTTER_TEST_COVERAGE_LIBRARIES=\$(seq -f 'package:pkg%g/' 0 23); exec bash $T/d_$v/replay.sh" | sed 's/LIBRARIES=\(\$(.*)\);/LIBRARIES="\1";/' > "$T/d_$v/all.sh"
done
cat "$T/d_b/all.sh"
for c in own all; do
  python3 "$AB" --name "one_test_coverage_$c" --pairs 15 --warmup 1 --a "env -i PATH=$PATH bash $T/d_a/$c.sh" --b "env -i PATH=$PATH bash $T/d_b/$c.sh"
  for v in a b; do sed -E 's/^(DA:[0-9]+),0$/\1 miss/; s/^(DA:[0-9]+),[0-9]+$/\1 hit/' "$T/d_$v/$c.lcov" > "$T/d_$v/$c.lines"; done
  cmp "$T/d_a/$c.lcov" "$T/d_b/$c.lcov" && echo "$c: LCOV identical, $(grep -c ^SF "$T/d_b/$c.lcov") files" | tee -a "$GITHUB_STEP_SUMMARY" || true
  cmp "$T/d_a/$c.lines" "$T/d_b/$c.lines" && echo "$c: same files, lines, hit and missed; $(grep -c ^DA "$T/d_b/$c.lcov") lines" | tee -a "$GITHUB_STEP_SUMMARY" || { diff "$T/d_a/$c.lcov" "$T/d_b/$c.lcov" | head -20; }
done
python3 "$AB" --name bazel_test_24_tests --pairs 10 --warmup 1 \
  --a "cd $T/ws_a && bazel test //packages/... --nocache_test_results" --b "cd $T/ws_b && bazel test //packages/... --nocache_test_results"
(cd "$T/ws_a" && bazel shutdown); (cd "$T/ws_b" && bazel shutdown)
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/private/tools:flutter_test_runner_test //flutter/tests/corpus/... //flutter/tests/dart_asset_fixture/... //flutter/tests/dbg_assert_fixture/... 2>&1 | tail -30
