#!/usr/bin/env bash
# L3 h15 (7th agent): bp.patch (the bounded file provider's path checks as a prefix test and == for its normalized POSIX
# paths, and the allowed-path walk stops at a directory it already added: lane 1's leads 2 and 4). Base f = gate + the
# filed L3 changes (once once2 rr pub salt dead norm); fbp = f + bp. Replay of the 300 deepest DartAnalyze and
# DartAnalyzerSummary requests of a clean lint of 1,000 one-file libraries (g-50), and of the 300 deepest DartAnalyze
# requests of 200 libraries of 50 files (g-f50, 10 layers), where the provider checks more own files. Tests on
# stack + gatetests + f + bp.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
FILED=(once once2 rr pub salt dead norm)
export EXTRA="--remote_download_outputs=all"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  python3 -m py_compile "$S" "$REPLAY" "$HEAD/.optlab/fold.py" "$HEAD/.optlab/gen_l1.py"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"
  arm tbp asp links s1 p0 fa b1 s3 p0a paths gate gatetests "${FILED[@]}" bp
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-f50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 10 --files 50
}
tools() {
  build_tool f "${STACK[@]}" "${FILED[@]}"
  build_tool fbp "${STACK[@]}" "${FILED[@]}" bp
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/fbp.aot" ]
}
seed() { (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/g.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }; B shutdown); }
graph1() { graph g-50; }
graph2() { graph g-f50; }
graph() {
  python3 "$S" run "$1" "$W/$1" "$W/g.cache"
  local E; E=$(cat "$SC/$1.execroot")
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-$1.json" --execroot="$E" --out="$RUNNER_TEMP/req-$1.json" | tee -a "$GITHUB_STEP_SUMMARY"
  (cd "$W/$1" && B shutdown) || true
}
rp() { # GRAPH NAME MNEMONIC ROUNDS BUDGET
  local g=$1 n=$2 m=$3 r=$4 b=$5 E; E=$(cat "$SC/$g.execroot")
  python3 "$REPLAY" run --name "$n" --requests="$RUNNER_TEMP/req-$g.json" --execroot="$E" --flag=--worker-timing --mnemonics="$m" \
    --last=300 --rounds="$r" --budget="$b" --arm "f=$TOOLS/f.aot" --arm "fbp=$TOOLS/fbp.aot"
}
ra() { rp g-50 ra-analyze-bp DartAnalyze 6 240; }
rs() { rp g-50 rs-summary-bp DartAnalyzerSummary 6 240; }
rf() { rp g-f50 rf-analyze-files-bp DartAnalyze 6 300; }
tests() {
  cd "$GITHUB_WORKSPACE/arm-tbp/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analyzer_summary_excludes_test //dart/private/tools:analysis_session_test
    //dart/tests/analyzer_summary_fixture/...)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-tbp.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tbp.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  pick -E '\[E\]' "$OUT/tests-tbp.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section seed seed tools
section graph1 graph1 seed
section ra ra graph1
section rs rs graph1
section graph2 graph2 seed
section rf rf graph2
section tests tests smoke
finish
