#!/usr/bin/env bash
# L3 h28 (8th agent): the memo-key half of ik alone (mko: summarizeMemoKey without the 'arg' lines, the salt covers the
# summaries), as recommended on #896 from h24's phases: store-on replay of the 300 deepest DartAnalyzerSummary requests of
# 1,000 one-file libraries, lr / lrmko / lrik; tests of mko.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
FILED=(once once2 rr once3 pub salt dead norm mk ms sess rb)
export EXTRA="--remote_download_outputs=all"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  python3 -m py_compile "$S" "$REPLAY"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"
  arm tmk asp links s1 p0 fa b1 s3 p0a paths gate gatetests "${FILED[@]}" mko
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool lr "${STACK[@]}" "${FILED[@]}"
  build_tool lrmko "${STACK[@]}" "${FILED[@]}" mko
  build_tool lrik "${STACK[@]}" "${FILED[@]}" ik
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/lrmko.aot" ]
}
seed() { (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/g.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }; B shutdown); }
graph1() {
  python3 "$S" run g-50 "$W/g-50" "$W/g.cache"
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-g-50.json" --execroot="$E" --out="$RUNNER_TEMP/req-g-50.json" | tee -a "$GITHUB_STEP_SUMMARY"
  (cd "$W/g-50" && B shutdown) || true
}
rs() {
  touch /tmp/optlab-store-on
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" run --name rs-summary-mko-store-on --requests="$RUNNER_TEMP/req-g-50.json" --execroot="$E" --flag=--worker-timing \
    --mnemonics=DartAnalyzerSummary --last=300 --rounds=7 --budget=330 --arm "lr=$TOOLS/lr.aot" --arm "lrmko=$TOOLS/lrmko.aot" --arm "lrik=$TOOLS/lrik.aot"
  rm -f /tmp/optlab-store-on
}
tests() {
  cd "$GITHUB_WORKSPACE/arm-tmk/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analysis_session_test //dart/private/tools:analysis_cache_test)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-tmk.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tmk.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  bazel shutdown
}
smoke setup
section tools tools smoke
section seed seed tools
section graph1 graph1 seed
section rs rs graph1
section tests tests smoke
finish
