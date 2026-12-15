#!/usr/bin/env bash
# L3 h12 (7th agent): replay of the 300 deepest DartAnalyzerSummary requests (h11 replayed only DartAnalyze ones) and the
# 300 deepest DartAnalyze again with rr.patch (the bounded provider's restricted-root test as a prefix test for normalized
# POSIX paths: once2's own check cost 5.2 % of a deep analyze request in h11). Tools: gate = all7 + #862 + #863 + #874 + knob;
# once; once2 (= once once2 rr); salt; all (= once once2 rr pub salt dead).
# rs1 summary, gate mode: gate once once2 all. ra1 analyze, gate mode: gate once2 all. rs2 summary, store on: gate salt all,
# then the salt/identity check. perf of the deepest summary requests on all. tests: the analyzer tests on
# stack + gatetests + once once2 rr pub salt dead.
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
  arm tfull asp links s1 p0 fa b1 s3 p0a paths gate gatetests once once2 rr pub salt dead
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool gate "${STACK[@]}"
  build_tool once "${STACK[@]}" once
  build_tool once2 "${STACK[@]}" once once2 rr
  build_tool salt "${STACK[@]}" salt
  build_tool all "${STACK[@]}" once once2 rr pub salt dead
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/gate.aot" ]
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
rs1() { rm -f /tmp/optlab-store-on /tmp/optlab-salt-check; rp rs1-summary-gate-mode DartAnalyzerSummary 5 330 gate once once2 all; }
ra1() { rm -f /tmp/optlab-store-on /tmp/optlab-salt-check; rp ra1-analyze-gate-mode DartAnalyze 5 260 gate once2 all; }
rs2() {
  touch /tmp/optlab-store-on
  rp rs2-summary-store-on DartAnalyzerSummary 5 300 gate salt all
  touch /tmp/optlab-salt-check
  local E; E=$(cat "$SC/g-50.execroot")
  # shellcheck disable=SC2046
  python3 "$REPLAY" run --name rs2-check --requests="$RUNNER_TEMP/req.json" --execroot="$E" --mnemonics=DartAnalyzerSummary --last=300 --rounds=1 --warmup=0 $(armargs gate salt)
  say "salt check (300 deepest summary requests, store on): salt same $(grep -c 'optlab: salt same' optlab-out/rs2-check.salt.log || true), SALT MISMATCH $(grep -c 'SALT MISMATCH' optlab-out/rs2-check.salt.log || true), identity same $(grep -c 'optlab: identity same' optlab-out/rs2-check.salt.log || true), IDENTITY MISMATCH $(grep -c 'IDENTITY MISMATCH' optlab-out/rs2-check.salt.log || true)"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
}
perfrun() {
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  local E; E=$(cat "$SC/g-50.execroot"); local a=all; [ -f "$TOOLS/all.aot" ] || a=gate
  python3 "$REPLAY" perf --name perf-sum-deep --requests="$RUNNER_TEMP/req.json" --execroot="$E" --flag=--worker-timing --arm "$a=$TOOLS/$a.aot" --mnemonics=DartAnalyzerSummary --last=100
}
tests() {
  cd "$GITHUB_WORKSPACE/arm-tfull/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analyzer_summary_excludes_test //dart/private/tools:summary_offsets_test
    //dart/private/tools:analysis_cache_test //dart/private/tools:analysis_session_test //dart/private/tools:project_layout_test)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-tfull.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tfull.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  pick -E '\[E\]' "$OUT/tests-tfull.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section graph graph tools
section rs1 rs1 graph
section ra1 ra1 graph
section rs2 rs2 graph
section perf perfrun graph
section tests tests smoke
finish
