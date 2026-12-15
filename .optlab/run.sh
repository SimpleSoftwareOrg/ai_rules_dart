#!/usr/bin/env bash
# L3 h13 (7th agent): norm.patch (absoluteInputPath: one pass over the code units instead of ten string scans; 9 % of a deep analyze request in h11 perf) alone on gate, replayed on the 300 deepest DartAnalyze and DartAnalyzerSummary requests of a clean lint of 1,000 libraries; analysis_session_test (has the absoluteInputPath equivalence test) on stack + norm.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
export EXTRA="--remote_download_outputs=all"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  python3 -m py_compile "$S" "$REPLAY" "$HEAD/.optlab/fold.py" "$HEAD/.optlab/gen_l1.py"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"
  arm tnorm asp links s1 p0 fa b1 s3 p0a paths gate gatetests norm
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool gate "${STACK[@]}"
  build_tool norm "${STACK[@]}" norm
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/norm.aot" ]
}
graph() {
  (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/g.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }; B shutdown)
  python3 "$S" run g-50 "$W/g-50" "$W/g.cache"
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-g-50.json" --execroot="$E" --out="$RUNNER_TEMP/req.json" | tee -a "$GITHUB_STEP_SUMMARY"
}
armargs() { local a out=(); for a in "$@"; do [ -f "$TOOLS/$a.aot" ] && out+=(--arm "$a=$TOOLS/$a.aot"); done; echo "${out[@]}"; }
rp() { # NAME MNEMONIC ROUNDS BUDGET ARMS...
  local n=$1 m=$2 r=$3 b=$4 E; shift 4; E=$(cat "$SC/g-50.execroot")
  # shellcheck disable=SC2046
  python3 "$REPLAY" run --name "$n" --requests="$RUNNER_TEMP/req.json" --execroot="$E" --flag=--worker-timing --mnemonics="$m" \
    --last=300 --rounds="$r" --budget="$b" $(armargs "$@")
}
ra() { rm -f /tmp/optlab-store-on /tmp/optlab-salt-check; rp ra-analyze-norm DartAnalyze 6 300 gate norm; }
rs() { rm -f /tmp/optlab-store-on /tmp/optlab-salt-check; rp rs-summary-norm DartAnalyzerSummary 6 300 gate norm; }
tests() {
  cd "$GITHUB_WORKSPACE/arm-tnorm/rules_dart"
  local T=(//dart/private/tools:analysis_session_test //dart/private/tools:analyzer_summary_test //dart/private/tools:analysis_cache_test)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-tnorm.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tnorm.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  pick -E 'absoluteInputPath|\[E\]' "$OUT/tests-tnorm.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section graph graph tools
section ra ra graph
section rs rs graph
section tests tests smoke
finish
