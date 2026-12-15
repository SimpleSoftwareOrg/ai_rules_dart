#!/usr/bin/env bash
# L3 h18 (7th agent): args.patch: the summary identity feeds each argument's kept SHA-256 instead of the argument (most are
# --summary paths). Store on. Base lfm = gate + once once2 rr once3 pub salt dead norm mk; lfma = lfm + args. Replay of the
# 300 deepest DartAnalyzerSummary requests at 1,000 one-file libraries; perf of what is left (store on, summary and analyze,
# on lfma); identity tests.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
FILED=(once once2 rr once3 pub salt dead norm mk)
export EXTRA="--remote_download_outputs=all"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  python3 -m py_compile "$S" "$REPLAY" "$HEAD/.optlab/fold.py" "$HEAD/.optlab/gen_l1.py"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"
  arm tma asp links s1 p0 fa b1 s3 p0a paths gate gatetests "${FILED[@]}" args
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool lfm "${STACK[@]}" "${FILED[@]}"
  build_tool lfma "${STACK[@]}" "${FILED[@]}" args
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/lfma.aot" ]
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
    --last=300 --rounds="$r" --budget="$b" --arm "lfm=$TOOLS/lfm.aot" --arm "lfma=$TOOLS/lfma.aot"
}
rs() { touch /tmp/optlab-store-on; rp g-50 rs-summary-args-store-on DartAnalyzerSummary 6 300; rm -f /tmp/optlab-store-on; }
perfrun() {
  touch /tmp/optlab-store-on
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" perf --name perf-sum-left --requests="$RUNNER_TEMP/req-g-50.json" --execroot="$E" --flag=--worker-timing --arm "lfma=$TOOLS/lfma.aot" --mnemonics=DartAnalyzerSummary --last=100
  python3 "$REPLAY" perf --name perf-an-left --requests="$RUNNER_TEMP/req-g-50.json" --execroot="$E" --flag=--worker-timing --arm "lfma=$TOOLS/lfma.aot" --mnemonics=DartAnalyze --last=100
  rm -f /tmp/optlab-store-on
}
tests() {
  cd "$GITHUB_WORKSPACE/arm-tma/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analysis_cache_test)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-tma.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tma.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  pick -E '\[E\]' "$OUT/tests-tma.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section seed seed tools
section graph1 graph1 seed
section rs rs graph1
section perf perfrun graph1
section tests tests smoke
finish
