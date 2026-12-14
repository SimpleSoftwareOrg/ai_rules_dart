#!/usr/bin/env bash
# L2: two modules per library and no transition of dart_test, timed, alone and on top of issue 747 (e2: no import-check stamps of
# libraries below linked programs). 200 libraries, 100 tests; clean lint with the tools from a disk cache and every library executed.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
SHAPES="both"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
arm e2 e2
mkdir -p "$GITHUB_WORKSPACE/arm-e2two"; cp -r "$HEAD/rules_dart" "$GITHUB_WORKSPACE/arm-e2two/"; (cd "$GITHUB_WORKSPACE/arm-e2two" && patch -p1 -s < "$HEAD/.optlab/patches/e2.patch")
declare -A RULESDIR=([base]="$BASE/rules_dart" [two]="$HEAD/rules_dart" [e2]="$GITHUB_WORKSPACE/arm-e2/rules_dart" [e2two]="$GITHUB_WORKSPACE/arm-e2two/rules_dart")
declare -A SHAPE=([both]="--tests 100 --bin" [tests]="--tests 100")
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
for s in $SHAPES; do
  for a in base two e2 e2two; do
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
  BUDGET=800 python3 "$F" "clean-lint-$s" clean 8 base="$W/base-$s" two="$W/two-$s" e2="$W/e2-$s" e2two="$W/e2two-$s"
done
