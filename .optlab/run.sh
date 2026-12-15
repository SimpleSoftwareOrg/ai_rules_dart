#!/usr/bin/env bash
# L3 h24 (8th agent). Base lr = L2's stack + #862 #863 #874 + every L3 change (once once2 rr once3 pub salt dead norm mk ms sess rb).
# ik: the summary identity and the unused-list memo key take the --summary values from the salt's line sum (#896 step 4):
#     replay of the 300 deepest DartAnalyzerSummary requests of 1,000 one-file libraries, store on.
# big: the 61k-file app (tools/perf generate --profile=app61k; core_big 20,000 files, api_models 10,082): cold lint of both,
#     then the big requests replayed with a fresh worker per round: lr against lrbp (= lr + bp: allowed-path walk stops at a
#     directory already added, prefix tests); perf and strace (file-system calls by kind) of the cold big analyze on lr.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=600
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
STACK=(asp links s1 p0 fa b1 s3 p0a paths gate knob)
FILED=(once once2 rr once3 pub salt dead norm mk ms sess rb)
export EXTRA="--remote_download_outputs=all"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
MN=(DartAnalyzerSummary DartAnalyze DartAnalyzerSummaryBig DartAnalyzeBig)
T=(); for m in "${MN[@]}"; do T+=("--worker_extra_flag=$m=--worker-timing"); done
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
setup() {
  python3 -m py_compile "$S" "$REPLAY" "$HEAD/.optlab/fold.py" "$HEAD/.optlab/gen_l1.py"
  rm -f /tmp/optlab-store-on /tmp/optlab-salt-check
  arm gate "${STACK[@]}"
  arm tik asp links s1 p0 fa b1 s3 p0a paths gate gatetests "${FILED[@]}" ik
  python3 "$HEAD/.optlab/gen_l1.py" "$W/seed" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 1
  python3 "$HEAD/.optlab/gen_l1.py" "$W/g-50" "$GITHUB_WORKSPACE/arm-gate/rules_dart" --layers 50
  cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/.bazelversion"
  (cd "$BASE/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" run --noshow_progress //perf:bench -- generate --profile=app61k --repo="$GITHUB_WORKSPACE/arm-gate" --out="$W/app" > "$OUT/gen-app.txt" 2>&1 || { tail -100 "$OUT/gen-app.txt"; exit 1; })
  (cd "$BASE/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  grep -c "arm-gate" "$W/app/MODULE.bazel"
  say "app: $(find "$W/app" -name '*.dart' | wc -l) Dart files; core_big $(find "$W/app/pkgs/core_big" -name '*.dart' | wc -l), api_models $(find "$W/app/pkgs/api_models" -name '*.dart' | wc -l)"
}
tools() {
  build_tool lr "${STACK[@]}" "${FILED[@]}"
  build_tool lrik "${STACK[@]}" "${FILED[@]}" ik
  build_tool lrbp "${STACK[@]}" "${FILED[@]}" bp
  (cd "$BASE/rules_dart" && bazel shutdown)
  ls -la "$TOOLS"; [ -f "$TOOLS/lr.aot" ]
}
seed() { (cd "$W/seed"; B build --noshow_progress --disk_cache="$W/g.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }; B shutdown); }
graph1() {
  python3 "$S" run g-50 "$W/g-50" "$W/g.cache"
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-g-50.json" --execroot="$E" --out="$RUNNER_TEMP/req-g-50.json" | tee -a "$GITHUB_STEP_SUMMARY"
  (cd "$W/g-50" && B shutdown) || true
}
rs() {
  [ -f "$TOOLS/lrik.aot" ] || { say "lrik did not build"; return 1; }
  touch /tmp/optlab-store-on
  local E; E=$(cat "$SC/g-50.execroot")
  python3 "$REPLAY" run --name rs-summary-ik-store-on --requests="$RUNNER_TEMP/req-g-50.json" --execroot="$E" --flag=--worker-timing \
    --mnemonics=DartAnalyzerSummary --last=300 --rounds=7 --budget=300 --arm "lr=$TOOLS/lr.aot" --arm "lrik=$TOOLS/lrik.aot"
  rm -f /tmp/optlab-store-on
}
app() {
  local t0 t1
  cd "$W/app"
  B build --noshow_progress --nobuild "${X[@]}" "${T[@]}" //pkgs/core_big //pkgs/api_models > "$OUT/app-fetch.txt" 2>&1 || { tail -100 "$OUT/app-fetch.txt"; exit 1; }
  t0=$(date +%s.%N)
  B build --noshow_progress --profile="$OUT/app-lint.prof.gz" "${X[@]}" "${T[@]}" //pkgs/core_big //pkgs/api_models > "$OUT/app-lint.txt" 2>&1 || { tail -100 "$OUT/app-lint.txt"; exit 1; }
  t1=$(date +%s.%N)
  say "app cold lint (bazel's tool = stack, lint of core_big + api_models): $(python3 -c "print(round($t1 - $t0, 1))") s; $(pick -E '[0-9] process' "$OUT/app-lint.txt" | tail -1)"
  profile_table "$OUT/app-lint.prof.gz"
  local ob; ob=$(B info output_base)
  pick -h ': timing ' "$ob"/bazel-workers/worker-*Big*.log | cut -c1-600 | tee -a "$GITHUB_STEP_SUMMARY"
  B aquery --noshow_progress "${X[@]}" "${T[@]}" --include_param_files --output=jsonproto '//pkgs/core_big + //pkgs/api_models' > "$RUNNER_TEMP/aq-app.json" 2> "$OUT/aq-app.err" || { tail -50 "$OUT/aq-app.err"; exit 1; }
  B info execution_root > "$OUT/app.execroot"
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-app.json" --execroot="$(cat "$OUT/app.execroot")" --out="$RUNNER_TEMP/req-app.json" --mnemonics='DartAnalyzeBig|DartAnalyzerSummaryBig' | tee -a "$GITHUB_STEP_SUMMARY"
  B shutdown || true
}
bigan() {
  python3 "$REPLAY" run --name big-analyze-bp --requests="$RUNNER_TEMP/req-app.json" --execroot="$(cat "$OUT/app.execroot")" --flag=--worker-timing \
    --mnemonics=DartAnalyzeBig --rounds=4 --budget=420 --arm "lr=$TOOLS/lr.aot" --arm "lrbp=$TOOLS/lrbp.aot"
}
bigsum() {
  python3 "$REPLAY" run --name big-summary-bp --requests="$RUNNER_TEMP/req-app.json" --execroot="$(cat "$OUT/app.execroot")" --flag=--worker-timing \
    --mnemonics=DartAnalyzerSummaryBig --rounds=3 --budget=200 --arm "lr=$TOOLS/lr.aot" --arm "lrbp=$TOOLS/lrbp.aot"
}
bigperf() {
  (sudo apt-get update -qq && sudo apt-get install -y -qq strace linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
  local E m; E=$(cat "$OUT/app.execroot")
  for m in DartAnalyzeBig DartAnalyzerSummaryBig; do
    python3 "$REPLAY" strace --name "strace-$m" --requests="$RUNNER_TEMP/req-app.json" --execroot="$E" --flag=--worker-timing --arm "lr=$TOOLS/lr.aot" --mnemonics="$m" || say "strace $m failed"
    python3 "$REPLAY" perf --name "perf-$m" --requests="$RUNNER_TEMP/req-app.json" --execroot="$E" --flag=--worker-timing --arm "lr=$TOOLS/lr.aot" --mnemonics="$m"
    pick ': timing ' "optlab-out/perf-$m.log" | cut -c1-700 | tee -a "$GITHUB_STEP_SUMMARY"
  done
}
tests() {
  cd "$GITHUB_WORKSPACE/arm-tik/rules_dart"
  local T=(//dart/private/tools:analyzer_summary_test //dart/private/tools:analysis_session_test //dart/private/tools:analysis_cache_test)
  bazel test --noshow_progress -k --test_output=errors "${T[@]}" > "$OUT/tests-tik.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-tik.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  pick -E '\[E\]' "$OUT/tests-tik.txt" | sort -u | head -30
  bazel shutdown
}
smoke setup
section tools tools smoke
section seed seed tools
section graph1 graph1 seed
section rs rs graph1
section app app tools
section bigperf bigperf app
section bigan bigan app
section bigsum bigsum app
section tests tests smoke
finish
