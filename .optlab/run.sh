#!/usr/bin/env bash
# L3 h26 (8th agent): ip again with enough pairs (h25 had 4: -19.3 %, 4/4): big summary requests of the 61k app, 6 rounds;
# and ip on the 300 deepest DartAnalyzerSummary requests of 1,000 one-file libraries (store off), where it should be neutral.
# (h25 header follows)
# L3 h25 (8th agent). Base lr = L2's stack + #862 #863 #874 + every L3 change (once once2 rr once3 pub salt dead norm mk ms sess rb).
# h24's big replays died: the 61k app runs the tools on Flutter's dartaotruntime, ours are built with rules_dart's Dart
# ("Wrong full snapshot version"): the replays now name the runtime of the g-50 execroot.
# sdk1: collections opened with no summary store, so the analyzer's library context builds no SDK BundleReader that
#       readSummariesWithOffsets replaces: replay of the 300 deepest DartAnalyze requests (1,000 one-file libs), store off.
# 61k app (core_big 20,000 files, api_models 10,082), cold big requests, fresh worker per round:
#   perf + strace of lr; DartAnalyzeBig lr / lrwk (no second stat per staged file) / lrbp (allowed-path walk stops early);
#   DartAnalyzerSummaryBig lr / lrip (part-of from the analyzer's own parse, not two parseString per source).
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=600
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
FILED=(once once2 rr once3 pub salt dead norm mk ms sess rb)
export EXTRA="--remote_download_outputs=all"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  python3 -m py_compile "$S" "$REPLAY" "$HEAD/.optlab/fold.py" "$HEAD/.optlab/gen_l1.py"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"
  arm tnew asp links s1 p0 fa b1 s3 p0a paths gate gatetests "${FILED[@]}" sdk1 ip wk
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
  cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/.bazelversion"
  (cd "$BASE/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" run --noshow_progress //perf:bench -- generate --profile=app61k --repo="$GITHUB_WORKSPACE/arm-gate" --out="$W/app" > "$OUT/gen-app.txt" 2>&1 || { tail -100 "$OUT/gen-app.txt"; exit 1; })
  (cd "$BASE/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
}
tools() {
  build_tool lr "${STACK[@]}" "${FILED[@]}"
  build_tool lrip "${STACK[@]}" "${FILED[@]}" ip
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/lr.aot" ]
}
seed() { (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/g.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }; B shutdown); }
graph1() {
  python3 "$S" run g-50 "$W/g-50" "$W/g.cache"
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-g-50.json" --execroot="$E" --out="$RUNNER_TEMP/req-g-50.json" | tee -a "$GITHUB_STEP_SUMMARY"
  python3 -c "import json,os,sys; print(os.path.join(sys.argv[1], json.load(open(sys.argv[2]))[0]['launch'][0]))" "$E" "$RUNNER_TEMP/req-g-50.json" > "$OUT/rt.txt"
  say "runtime of our tools: $(cat "$OUT/rt.txt")"; [ -x "$(cat "$OUT/rt.txt")" ]
  (cd "$W/g-50" && B shutdown) || true
}
ra() {
  [ -f "$TOOLS/lrip.aot" ] || { say "lrip did not build"; return 1; }
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" run --name rs-summary-ip-store-off --requests="$RUNNER_TEMP/req-g-50.json" --execroot="$E" --flag=--worker-timing \
    --mnemonics=DartAnalyzerSummary --last=300 --rounds=7 --budget=200 --arm "lr=$TOOLS/lr.aot" --arm "lrip=$TOOLS/lrip.aot"
}
app() {
  local t0 t1
  cd "$W/app"
  B build --noshow_progress "${X[@]}" //pkgs/core_big //pkgs/api_models > "$OUT/app-lint.txt" 2>&1 || { tail -100 "$OUT/app-lint.txt"; exit 1; }
  B aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto '//pkgs/core_big + //pkgs/api_models' > "$RUNNER_TEMP/aq-app.json" 2> "$OUT/aq-app.err" || { tail -50 "$OUT/aq-app.err"; exit 1; }
  B info execution_root > "$OUT/app.execroot"
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-app.json" --execroot="$(cat "$OUT/app.execroot")" --out="$RUNNER_TEMP/req-app.json" --mnemonics='DartAnalyzeBig|DartAnalyzerSummaryBig' | tee -a "$GITHUB_STEP_SUMMARY"
  B shutdown || true
}
bigsum() {
  python3 "$REPLAY" run --name big-summary-ip --requests="$RUNNER_TEMP/req-app.json" --execroot="$(cat "$OUT/app.execroot")" --runtime="$(cat "$OUT/rt.txt")" --flag=--worker-timing \
    --mnemonics=DartAnalyzerSummaryBig --rounds=6 --budget=480 --arm "lr=$TOOLS/lr.aot" --arm "lrip=$TOOLS/lrip.aot"
}
bigan() {
  python3 "$REPLAY" run --name big-analyze-wk-bp --requests="$RUNNER_TEMP/req-app.json" --execroot="$(cat "$OUT/app.execroot")" --runtime="$(cat "$OUT/rt.txt")" --flag=--worker-timing \
    --mnemonics=DartAnalyzeBig --rounds=3 --budget=420 --arm "lr=$TOOLS/lr.aot" --arm "lrwk=$TOOLS/lrwk.aot" --arm "lrbp=$TOOLS/lrbp.aot"
}
bigperf() {
  (sudo apt-get update -qq && sudo apt-get install -y -qq strace linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  local E m; E=$(cat "$OUT/app.execroot")
  for m in DartAnalyzeBig DartAnalyzerSummaryBig; do
    python3 "$REPLAY" perf --name "perf-$m" --requests="$RUNNER_TEMP/req-app.json" --execroot="$E" --runtime="$(cat "$OUT/rt.txt")" --flag=--worker-timing --arm "lr=$TOOLS/lr.aot" --mnemonics="$m"
    pick ': timing ' "optlab-out/perf-$m.log" | cut -c1-700 | tee -a "$GITHUB_STEP_SUMMARY"
  done
  python3 "$REPLAY" strace --name strace-DartAnalyzeBig --requests="$RUNNER_TEMP/req-app.json" --execroot="$E" --runtime="$(cat "$OUT/rt.txt")" --flag=--worker-timing --arm "lr=$TOOLS/lr.aot" --mnemonics=DartAnalyzeBig || say "strace failed"
}
tests() {
  cd "$GITHUB_WORKSPACE/arm-tnew/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analysis_session_test //dart/private/tools:analysis_cache_test
    //dart/private/tools:summary_offsets_test //dart/private/tools:analyzer_summary_excludes_test //dart/tests/analyzer_summary_fixture/...)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-tnew.txt" 2>&1 || true
  pick -E '^//.* (FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tnew.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  say "tests (sdk1 ip wk together): $(pick -cE '^//.* PASSED' "$OUT/tests-tnew.txt") passed, $(pick -cE '^//.* (FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tnew.txt") not"
  pick -E '\[E\]' "$OUT/tests-tnew.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section seed seed tools
section graph1 graph1 seed
section app app tools
section bigsum bigsum app graph1
section ra ra graph1
finish
