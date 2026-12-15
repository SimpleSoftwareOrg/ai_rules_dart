#!/usr/bin/env bash
# L3 h6: what the analyzer workers' store (--analysis-cache-mb, default 1,024) costs and saves at depth, after #862/#863.
# Arm tree: both = all7 + p0a + paths (lane 2's stacked tree with #862 and #863). Two copies of a gen_l1 workspace of 1,000
# one-file libraries (50 layers): mb1024 (default) and mb0 (--analysis-cache-mb=0: no store, sessions, memos, salts or
# summary identities). Flows, alternating arms: clean lint (fresh workers, tools from a disk cache) x5; then on the warm
# servers and workers a body edit of the lowest layer x8 and a new public API in the lowest layer x6. Worker time per round.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; F="$HEAD/.optlab/flow.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
ARMS="mb1024 mb0"
setup() {
  python3 -m py_compile "$F"
  arm both asp links s1 p0 fa b1 s3 p0a paths
  local a mb
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-both/rules_dart" --layers 1
  for a in $ARMS; do
    python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "$GITHUB_WORKSPACE/arm-both/rules_dart" --layers 50
    mb=${a#mb}
    { for m in DartAnalyze DartAnalyzerSummary; do
        echo "build --worker_extra_flag=$m=--worker-timing"
        [ "$mb" = 1024 ] || echo "build --worker_extra_flag=$m=--analysis-cache-mb=$mb"
      done; } >> "$W/$a/.bazelrc"
    tail -4 "$W/$a/.bazelrc"
  done
}
seed() {
  (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/tools.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }
   pick processes "$OUT/seed.txt" | tail -1; B shutdown)
  local a; for a in $ARMS; do cp -r "$W/tools.cache" "$W/$a.cache"; done
}
args() { local a; for a in $ARMS; do printf '%s ' "$a=$W/$a"; done; }
clean5() {
  FLAGS="--disk_cache={ws}.run" WTIME=1 GROUPS_=+dart_analyze BUDGET=600 python3 "$F" clean-lint-1000 clean 5 $(args)
}
edits() {
  FLAGS="" WTIME=1 GROUPS_=+dart_analyze EDIT=l0/p0_0/lib/x.dart BUDGET=300 python3 "$F" body-edit-1000 body-edit 8 $(args)
  FLAGS="" WTIME=1 GROUPS_=+dart_analyze EDIT=l0/p0_1/lib/x.dart BUDGET=420 python3 "$F" api-edit-1000 api-edit 6 $(args)
  local a; for a in $ARMS; do (cd "$W/$a" && B shutdown); done
}
smoke setup
section seed seed smoke
section clean5 clean5 seed
section edits edits clean5
finish
