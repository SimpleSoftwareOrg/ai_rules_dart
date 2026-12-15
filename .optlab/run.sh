#!/usr/bin/env bash
# L3 h14 (7th agent): once3.patch (the unused-inputs list of a summary request takes the bundles read when the collection was opened, instead of reading and parsing every summary a third time; 26 % of a deep summary request in h12 perf). Base o2 = gate + once once2 rr (#895); o3 = o2 + once3. Replayed on the 300 deepest DartAnalyzerSummary requests of a clean lint of 1,000 libraries, gate mode and store on; summary tests on stack + gatetests + once once2 rr once3.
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
  arm to3 asp links s1 p0 fa b1 s3 p0a paths gate gatetests once once2 rr once3
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool o2 "${STACK[@]}" once once2 rr
  build_tool o3 "${STACK[@]}" once once2 rr once3
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/o3.aot" ]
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
rs() { rm -f /tmp/optlab-store-on /tmp/optlab-salt-check; rp rs-summary-once3 DartAnalyzerSummary 6 330 o2 o3; }
perfrun() { # store on: where the 25 ms per deep summary request before staging go (layout lap 8.7 s vs 1.1 s per 300 in h12)
  touch /tmp/optlab-store-on
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" perf --name perf-sum-store --requests="$RUNNER_TEMP/req.json" --execroot="$E" --flag=--worker-timing --arm "o3=$TOOLS/o3.aot" --mnemonics=DartAnalyzerSummary --last=100
  rm -f /tmp/optlab-store-on
}
rss() { touch /tmp/optlab-store-on; rp rss-summary-once3-store-on DartAnalyzerSummary 5 330 o2 o3; rm -f /tmp/optlab-store-on; }
tests() {
  cd "$GITHUB_WORKSPACE/arm-to3/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analyzer_summary_excludes_test //dart/private/tools:summary_offsets_test //dart/tests/analyzer_summary_fixture/...)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-to3.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-to3.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  pick -E 'unused|\[E\]' "$OUT/tests-to3.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section graph graph tools
section rs rs graph
section rss rss graph
section perf perfrun graph
section tests tests smoke
finish
