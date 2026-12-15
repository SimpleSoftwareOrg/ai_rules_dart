#!/usr/bin/env bash
# L3 h2: the analyzer workers' store budget (--analysis-cache-mb, 1,024 MB per process by default, 8 processes) against time
# and memory, on lane 2's stacked tree (all7). gen_l1 workspace of 500 packages (25 layers, 3 files each), one copy per budget:
# 1024 (default), 64, 8, 0 (no store, so no sessions or memos either). Per arm: a clean lint from a tools cache, then a session
# that toggles one public API of the lowest layer between two states (a branch switch: requests recur, so the store can
# answer), no disk cache; alternating arms. Then 6 unique API edits on the default arm: how fast the stores grow.
set -euo pipefail
export SECTION_LIMIT=1200 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; SP="$HEAD/.optlab/store.py"; F="$HEAD/.optlab/flow.py"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
ARMS="mb1024 mb64 mb8 mb0"
setup() {
  python3 -m py_compile "$SP" "$F"
  arm all7 asp links s1 p0 fa b1 s3
  local a mb
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-all7/rules_dart" --layers 1 --files 3
  for a in $ARMS; do
    python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "$GITHUB_WORKSPACE/arm-all7/rules_dart" --layers 25 --files 3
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
toggle() {
  local a args=()
  # the first lint of each arm: tools from its cache, everything else built; untimed here (flow clean, one round)
  for a in $ARMS; do args+=("$a=$W/$a"); done
  FLAGS="--disk_cache={ws}.cache" GROUPS_=+dart_analyze WTIME=1 python3 "$F" first-lint clean 1 "${args[@]}"
  SKIP=2 python3 "$SP" toggle toggle-500 8 l0/p0_0/lib/x.dart "${args[@]}"
}
grow() {
  UNIQUE=1 SKIP=0 python3 "$SP" toggle grow-500 6 l0/p0_1/lib/x.dart "mb1024=$W/mb1024" "mb8=$W/mb8"
  local a; for a in $ARMS; do (cd "$W/$a" && B shutdown); done
}
smoke setup
section seed seed smoke
section toggle toggle seed
section grow grow toggle
finish
