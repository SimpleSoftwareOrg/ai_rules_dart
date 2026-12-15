#!/usr/bin/env bash
# L3 h21 (7th agent): perf only: what is left in the 100 deepest DartAnalyze and DartAnalyzerSummary requests of a clean
# lint of 1,000 one-file libraries with every L3 change (once once2 rr once3 pub salt dead norm mk ms sess), store on and off.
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
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool lt "${STACK[@]}" "${FILED[@]}"
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/lt.aot" ]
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
perfrun() {
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  local E m s; E=$(cat "$SC/g-50.execroot")
  for s in off on; do
    if [ "$s" = on ]; then touch /tmp/optlab-store-on; else rm -f /tmp/optlab-store-on; fi
    for m in DartAnalyzerSummary DartAnalyze; do
      python3 "$REPLAY" perf --name "perf-$m-$s" --requests="$RUNNER_TEMP/req-g-50.json" --execroot="$E" --flag=--worker-timing --arm "lt=$TOOLS/lt.aot" --mnemonics="$m" --last=100
    done
  done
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
section perf perfrun graph1
finish
