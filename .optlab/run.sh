#!/usr/bin/env bash
# L2, second agent, run 4: the lane's issues together ("all7": 760 asp, 783 links, 802 s1, 810 p0, 812 fa, 821 b1, 822 s3) against
# main, through Bazel: clean lint (tools from a disk cache), an API edit of the lowest layer and a leaf body edit, at 300 packages
# with 60 tests, then one clean lint each at 1,000 packages in 50 layers. 815 (prebuilt analyzer) acts on a first lint only: not here.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze,+dart_format)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)

setup() {
  arm all7 asp links s1 p0 fa b1 s3
  python3 "$HEAD/.optlab/gen_l1.py" "$W/main" "$BASE/rules_dart" --layers 15 --tests 60 --identity --options
  python3 "$HEAD/.optlab/gen_l1.py" "$W/all7" "$GITHUB_WORKSPACE/arm-all7/rules_dart" --layers 15 --tests 60 --identity --options
  python3 "$HEAD/.optlab/gen_l1.py" "$W/main1k" "$BASE/rules_dart" --layers 50 --options
  python3 "$HEAD/.optlab/gen_l1.py" "$W/all71k" "$GITHUB_WORKSPACE/arm-all7/rules_dart" --layers 50 --options
}

# The tools of each arm into its disk cache: a lint of one package of the lowest layer, and of its test.
seed() {
  local a
  for a in main all7; do
    (cd "$W/$a"; B build --noshow_progress -k --disk_cache="$W/$a.cache" "${X[@]}" "${T[@]}" //l0/... > "$OUT/seed-$a.txt" 2>&1 || { tail -80 "$OUT/seed-$a.txt"; exit 1; }
     grep processes "$OUT/seed-$a.txt" | tail -1; B clean 2> /dev/null; B shutdown)
    cp -r "$W/$a.cache" "$W/${a}1k.cache"
  done
}

flows300() {
  export FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze,+dart_format
  BUDGET=420 python3 "$F" clean-lint-300-tests clean 6 main="$W/main" all7="$W/all7"
  EDIT=l0/p0_0/lib/x.dart BUDGET=120 python3 "$F" api-edit-300 api-edit 6 main="$W/main" all7="$W/all7"
  EDIT=l14/p14_0/lib/x.dart BUDGET=40 python3 "$F" leaf-edit-300 body-edit 10 main="$W/main" all7="$W/all7"
  for a in main all7; do (cd "$W/$a" && B shutdown); done
}

flows1k() {
  export FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze,+dart_format
  BUDGET=1 python3 "$F" clean-lint-1000 clean 1 main="$W/main1k" all7="$W/all71k"
  for a in main1k all71k; do (cd "$W/$a" && B shutdown); done
}

smoke setup
section seed seed smoke
section flows300 flows300 seed
section flows1k flows1k seed
finish
