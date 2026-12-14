#!/usr/bin/env bash
# L2: the clean lint with a test's modules registered by the aspect on its deps (asp, this branch), against main and issue 760's first diff (two).
# 200 libraries, 100 tests; the tools come from a disk cache and every library is executed.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
SHAPES="both tests"
arm two two
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
declare -A RULESDIR=([base]="$BASE/rules_dart" [two]="$GITHUB_WORKSPACE/arm-two/rules_dart" [asp]="$HEAD/rules_dart")
declare -A SHAPE=([both]="--tests 100 --bin" [tests]="--tests 100")
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
for s in $SHAPES; do
  for a in base two asp; do
    D="$W/$a-$s"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 10 ${SHAPE[$s]}
    [ $a = base ] || cp -r "$W/base-$s.cache" "$D.cache"  # the tools are the same in every arm
    (cd "$D"; t=$(grep -l dart_test\( l*/*/BUILD.bazel | head -1); p=//$(dirname "$t")
     mkdir -p seed; echo "void main() => print('seed');" > seed/main.dart  # a binary without libraries: its tools come from the cache too
     printf 'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "exe", main = "main.dart")\n' > seed/BUILD.bazel
     B test --noshow_progress --disk_cache="$D.cache" "$p:all" 2>&1 | grep -E 'ERROR|processes'
     B build --noshow_progress --disk_cache="$D.cache" "${X[@]}" "$p:all" 2>&1 | grep -E 'ERROR|processes'
     B build --noshow_progress --disk_cache="$D.cache" //seed:exe 2>&1 | grep -E 'ERROR|processes'
     B clean; du -sh "$D.cache")
  done
  export FLAGS="--disk_cache={ws}.run"
  BUDGET=570 python3 "$F" "clean-lint-$s" clean 8 base="$W/base-$s" two="$W/two-$s" asp="$W/asp-$s"
done
