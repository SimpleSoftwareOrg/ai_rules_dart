#!/usr/bin/env bash
# L2, second agent: 823 (h5), 824 (h1) and the cheaper request identity (h9) through Bazel by the time the workers spent on their
# requests (--worker-timing totals summed per build), besides the wall: clean lint of 300 packages of 4 files in 15 layers.
# links: main with 783. h1, h5: links and one of them. s1: links and 802. s1h9: s1 and h9 (h9 is small once 802 has removed the SDK files).
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; ARMS2="links h1 h5 s1 s1h9"
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
setup() {
  arm links links; arm h1 links h1; arm h5 links h5; arm s1 links s1; arm s1h9 links s1 h9
  local a; for a in $ARMS2; do python3 "$HEAD/.optlab/gen_l1.py" "$W/$a" "$GITHUB_WORKSPACE/arm-$a/rules_dart" --layers 15 --files 4; done
}
seed() {
  local a
  for a in $ARMS2; do
    (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/shared.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 || { tail -60 "$OUT/seed-$a.txt"; exit 1; }
     B clean 2> /dev/null; B shutdown)
  done
  for a in $ARMS2; do cp -r "$W/shared.cache" "$W/$a.cache"; done; du -sh "$W/shared.cache"
}
small() {
  export FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze
  BUDGET=330 python3 "$F" small-parts-300x4 clean 5 links="$W/links" h1="$W/h1" h5="$W/h5"
  BUDGET=220 python3 "$F" identity-300x4 clean 5 s1="$W/s1" s1h9="$W/s1h9"
}
outputs() {
  local a
  for a in $ARMS2; do (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/$a.run" --remote_download_outputs=all "${X[@]}" //... 2>&1 | grep -E 'ERROR|processes' || true
    cd bazel-bin; find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"); (cd "$W/$a" && B shutdown); done
  for a in h1 h5 s1h9; do say "outputs of $a: $(wc -l < "$OUT/outputs-links.txt") files, $(diff "$OUT/outputs-links.txt" "$OUT/outputs-$a.txt" | grep -c '^[<>]' || true) lines differ from links"; done
}
smoke setup
section seed seed smoke
section small small seed
section outputs outputs small
finish
