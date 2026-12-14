#!/usr/bin/env bash
# L2: two modules per library and no transition of dart_test, timed: 200 libraries, 100 tests, with and without two binaries.
# The tools (and the few libraries below one test) come from a disk cache that the timed builds only read, as on a CI with a cache.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
declare -A RULESDIR=([base]="$BASE/rules_dart" [two]="$HEAD/rules_dart")
declare -A SHAPE=([both]="--tests 100 --bin" [tests]="--tests 100")
for s in both tests; do
  for a in base two; do
    D="$W/$a-$s"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 10 ${SHAPE[$s]}
    (cd "$D"; t=$(grep -l dart_test\( l*/*/BUILD.bazel | head -1); p=//$(dirname "$t")
     bazel --host_jvm_args=-Xmx2500m test --noshow_progress --disk_cache="$D.cache" "$p:all" 2>&1 | grep -E 'ERROR|processes'
     bazel --host_jvm_args=-Xmx2500m build --noshow_progress --disk_cache="$D.cache" "${X[@]}" "$p:all" 2>&1 | grep -E 'ERROR|processes'
     mkdir -p seed; echo "void main() => print('seed');" > seed/main.dart  # a binary without libraries: its tools come from the cache too
     printf 'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "exe", main = "main.dart")\n' > seed/BUILD.bazel
     bazel --host_jvm_args=-Xmx2500m build --noshow_progress --disk_cache="$D.cache" //seed:exe 2>&1 | grep -E 'ERROR|processes'
     du -sh "$D.cache")
  done
  export FLAGS="--disk_cache={ws}.cache --noremote_upload_local_results"
  BUDGET=260 python3 "$F" "clean-lint-$s" clean 8 base="$W/base-$s" two="$W/two-$s"
  if [ $s = both ]; then CMD=test BUDGET=150 python3 "$F" "clean-test-$s" clean 6 base="$W/base-$s" two="$W/two-$s"; fi
  for a in base two; do (cd "$W/$a-$s" && bazel shutdown); done
done
cd "$HEAD/rules_dart"; say "the 12 tests that counted one module per library, and the product tests"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("kernel_test|modular_chain|layering|srcs_dir_module|link_modules|foreign_tool", tests(//dart/tests/...))' 2>/dev/null) 2>&1 | grep -vE ' PASSED in ' | tail -25 | tee -a "$GITHUB_STEP_SUMMARY"
