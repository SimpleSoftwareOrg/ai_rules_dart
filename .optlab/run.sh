#!/usr/bin/env bash
# L3 h11 (7th agent): the analyzer worker's per-request closure costs, replayed: the 300 deepest requests of a clean lint of
# 1,000 one-file libraries (DartAnalyze and DartAnalyzerSummary), one fresh worker per arm and round, alternating, outputs
# and responses compared (replay.py). Tools: gate = all7 + #862 + #863 + #874 + knob (/tmp/optlab-store-on: store on for
# every request); once (+ once.patch), once2 (+ once.patch + once2.patch: listed summaries read past the bounded provider),
# pub (+ pub.patch), salt (+ salt.patch), all (+ once once2 pub salt dead).
# R1 gate mode (store off for one-file requests): gate once once2 pub all. R2 store on: gate salt all, with the salt check
# file for a last check run of salt. Then perf of the deepest requests on `all` (what is left).
set -euo pipefail
export SECTION_LIMIT=1000 SMOKE_LIMIT=300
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
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
}
tools() {
  build_tool gate "${STACK[@]}"
  build_tool once "${STACK[@]}" once
  build_tool once2 "${STACK[@]}" once once2
  build_tool pub "${STACK[@]}" pub
  build_tool salt "${STACK[@]}" salt
  build_tool all "${STACK[@]}" once once2 pub salt dead
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/gate.aot" ]
}
graph() {
  (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/g.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }; B shutdown)
  python3 "$S" run g-50 "$W/g-50" "$W/g.cache"
  python3 "$S" table
}
capture() {
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-g-50.json" --execroot="$E" --out="$RUNNER_TEMP/req.json" | tee -a "$GITHUB_STEP_SUMMARY"
  python3 - "$RUNNER_TEMP/req.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1])); print(len(r), "requests;", r[0]["launch"][:2])
for m in ("DartAnalyze", "DartAnalyzerSummary"):
    x = sorted(sum(a == "--summary" for a in q["args"]) for q in r if q["mnemonic"] == m); print(m, len(x), "summaries min/median/max", x[0], x[len(x)//2], x[-1])
PY
}
armargs() { local a out=(); for a in "$@"; do [ -f "$TOOLS/$a.aot" ] && out+=(--arm "$a=$TOOLS/$a.aot"); done; echo "${out[@]}"; }
r1() {
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  local E; E=$(cat "$SC/g-50.execroot")
  # shellcheck disable=SC2046
  python3 "$REPLAY" run --name r1-deep-gate-mode --requests="$RUNNER_TEMP/req.json" --execroot="$E" --flag=--worker-timing \
    --last=300 --rounds=5 --budget=420 $(armargs gate once once2 pub all)
}
r2() {
  touch /tmp/optlab-store-on
  local E; E=$(cat "$SC/g-50.execroot")
  # shellcheck disable=SC2046
  python3 "$REPLAY" run --name r2-deep-store-on --requests="$RUNNER_TEMP/req.json" --execroot="$E" --flag=--worker-timing \
    --last=300 --rounds=5 --budget=360 $(armargs gate salt all)
  touch /tmp/optlab-salt-check
  # shellcheck disable=SC2046
  python3 "$REPLAY" run --name r2-check --requests="$RUNNER_TEMP/req.json" --execroot="$E" --last=300 --rounds=1 --warmup=0 $(armargs gate salt)
  say "salt check (300 deepest, store on): salt same $(grep -c 'optlab: salt same' optlab-out/r2-check.salt.log || true), SALT MISMATCH $(grep -c 'SALT MISMATCH' optlab-out/r2-check.salt.log || true), identity same $(grep -c 'optlab: identity same' optlab-out/r2-check.salt.log || true), IDENTITY MISMATCH $(grep -c 'IDENTITY MISMATCH' optlab-out/r2-check.salt.log || true)"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
}
perfrun() {
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  local E; E=$(cat "$SC/g-50.execroot"); local a=all; [ -f "$TOOLS/all.aot" ] || a=gate
  local P=(--requests="$RUNNER_TEMP/req.json" --execroot="$E" --flag=--worker-timing --arm "$a=$TOOLS/$a.aot")
  python3 "$REPLAY" perf --name perf-an-deep "${P[@]}" --mnemonics=DartAnalyze --last=100
  python3 "$REPLAY" perf --name perf-sum-deep "${P[@]}" --mnemonics=DartAnalyzerSummary --last=100
}
smoke setup
section tools tools smoke
section graph graph tools
section capture capture graph
section r1 r1 capture
section r2 r2 capture
section perf perfrun capture
finish
