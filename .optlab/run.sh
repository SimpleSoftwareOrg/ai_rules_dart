#!/usr/bin/env bash
# L2, fifth agent, run s9sum. Runs s9why/s9short (49507827753, 49511242501): an analysis's project laid out under a short
# directory opens its analysis context 2x faster (replay -25.8 %, Bazel DartAnalyze worker time -22 %). Does the same hold
# for summary requests, which lay their stage out in the execroot too? short2.patch = short.patch + the same for a
# summarize request without a session (--stage-dir moved to <root>/s, printed paths mapped back, stage left empty).
# replay: the 200 DartAnalyzerSummary requests with the most summaries of 300 one-file packages, base vs short (pid).
# bazel: clean lint of 300 packages, laps vs short2 with the flag for both analyzer pools, 8 pairs; outputs compared.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900 SECTION_LIMIT=1100
W="$RUNNER_TEMP/ws"; R="$RUNNER_TEMP/req.json"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
setup() {
  python3 -m py_compile "$REPLAY" "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/flow.py"
  build_tool short2 short2
  ls -la "$TOOLS"; test -s "$TOOLS/short2.aot"
  (cd "$BASE/rules_dart" && bazel shutdown)
  arm laps laps; arm short2 short2
  python3 "$HEAD/.optlab/gen_l1.py" "$W/laps" "$GITHUB_WORKSPACE/arm-laps/rules_dart" --layers 15
  python3 "$HEAD/.optlab/gen_l1.py" "$W/short2" "$GITHUB_WORKSPACE/arm-short2/rules_dart" --layers 15
  printf '%s\n' "build --worker_extra_flag=DartAnalyze=--optlab-short-root=pid" "build --worker_extra_flag=DartAnalyzerSummary=--optlab-short-root=pid" >> "$W/short2/.bazelrc"
}
capture() {
  python3 "$HEAD/.optlab/gen_l1.py" "$W/ws" "$BASE/rules_dart" --layers 15
  cd "$W/ws"
  last 3 B build --noshow_progress "${X[@]}" //...
  B aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -40 "$RUNNER_TEMP/aq.err"; exit 1; }
  B info execution_root 2> /dev/null > "$RUNNER_TEMP/execroot"
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$(cat "$RUNNER_TEMP/execroot")" --out="$R" --mnemonics DartAnalyzerSummary | tee -a "$GITHUB_STEP_SUMMARY"
  B shutdown
}
replay() {
  python3 "$REPLAY" run --name sum-300 --requests="$R" --execroot="$(cat "$RUNNER_TEMP/execroot")" --flag=--worker-timing --last=200 \
    --rounds=6 --budget=420 --arm base="$TOOLS/short2.aot" --arm short="$TOOLS/short2.aot" --armflag short=--optlab-short-root=pid
}
seed() {
  local a
  for a in laps short2; do
    (cd "$W/$a"; last 2 B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0; B clean 2> /dev/null; B shutdown)
  done
}
bazel_ab() {
  FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=600 \
    python3 "$HEAD/.optlab/flow.py" short2-clean-300 clean 8 laps="$W/laps" short2="$W/short2"
  local a
  for a in laps short2; do
    (cd "$W/$a"; B build --noshow_progress --remote_download_outputs=all --disk_cache="$W/$a.run" "${X[@]}" //... > "$OUT/final-$a.txt" 2>&1 || { tail -50 "$OUT/final-$a.txt"; exit 1; }
     cd bazel-bin; find . \( -name '*.analyzed' -o -name '*.sum' -o -name '*.unused_inputs' -o -name '*.digest' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"; cd ..; B shutdown)
  done
  say "outputs: $(wc -l < "$OUT/outputs-laps.txt") files, $(diff "$OUT/outputs-laps.txt" "$OUT/outputs-short2.txt" | grep -c '^[<>]' || true) lines differ"
}
smoke setup
section capture capture smoke
section replay replay capture
section seed seed smoke
section bazel_ab bazel_ab seed
finish
