#!/usr/bin/env bash
# L3 h22 (7th agent): rb.patch: summaries read for the analyzer come straight from the worker's byte cache (no file object,
# no second p.normalize of a normalized path; SummaryByteCache.readBytes normalizes through _absNorm): 6.5 % of a deep
# analyze request in h21 perf. Store off. Base lt = gate + every L3 change (once once2 rr once3 pub salt dead norm mk ms
# sess); ltrb = lt + rb. Replay of the 300 deepest DartAnalyze and DartAnalyzerSummary requests at 1,000 one-file libraries; tests.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
FILED=(once once2 rr once3 pub salt dead norm mk ms sess)
export EXTRA="--remote_download_outputs=all"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  python3 -m py_compile "$S" "$REPLAY" "$HEAD/.optlab/fold.py" "$HEAD/.optlab/gen_l1.py"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"
  arm trb asp links s1 p0 fa b1 s3 p0a paths gate gatetests "${FILED[@]}" rb
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool lt "${STACK[@]}" "${FILED[@]}"
  build_tool ltrb "${STACK[@]}" "${FILED[@]}" rb
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/ltrb.aot" ]
}
seed() { (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/g.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }; B shutdown); }
graph1() { graph g-50; }
graph() {
  python3 "$S" run "$1" "$W/$1" "$W/g.cache"
  local E; E=$(cat "$SC/$1.execroot")
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-$1.json" --execroot="$E" --out="$RUNNER_TEMP/req-$1.json" | tee -a "$GITHUB_STEP_SUMMARY"
  (cd "$W/$1" && B shutdown) || true
}
rp() { # GRAPH NAME MNEMONIC ROUNDS BUDGET
  local g=$1 n=$2 m=$3 r=$4 b=$5 E; E=$(cat "$SC/$g.execroot")
  python3 "$REPLAY" run --name "$n" --requests="$RUNNER_TEMP/req-$g.json" --execroot="$E" --flag=--worker-timing --mnemonics="$m" \
    --last=300 --rounds="$r" --budget="$b" --arm "lt=$TOOLS/lt.aot" --arm "ltrb=$TOOLS/ltrb.aot"
}
ra() { rm -f /tmp/optlab-store-on; rp g-50 ra-analyze-rb DartAnalyze 7 280; }
rs() { rm -f /tmp/optlab-store-on; rp g-50 rs-summary-rb DartAnalyzerSummary 7 280; }
tests() {
  cd "$GITHUB_WORKSPACE/arm-trb/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analyzer_summary_excludes_test //dart/private/tools:analysis_session_test //dart/tests/analyzer_summary_fixture/...)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-trb.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-trb.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  pick -E '\[E\]' "$OUT/tests-trb.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section seed seed tools
section graph1 graph1 seed
section ra ra graph1
section rs rs graph1
section tests tests smoke
finish
