#!/usr/bin/env bash
# L2, fifth agent, run s9why. Main 5c7ee7d04 with #783 (links) and finer laps of an analysis's `open` phase (laps.patch).
# S9: an analysis without a session (--analysis-session-files=0) spent 278 s in `open` against 223 s with a new session per
# request that nobody used again (1,000 packages, run 49475701059). Why? Replay of the DartAnalyze requests of 300 one-file
# packages in 15 layers (the 200 with the most summaries), one worker per arm and round: sess (every request opens a session,
# --analysis-session-min-files=0) against nosess; then perf and strace of each arm; then nosess with a larger new
# generation (GC). T0: the timing lines name their output (subject.patch), tools' tests with it.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900 SECTION_LIMIT=1100
W="$RUNNER_TEMP/ws"; R="$RUNNER_TEMP/req.json"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
setup() {
  python3 -m py_compile "$REPLAY" "$HEAD/.optlab/gen_l1.py"
  build_tool laps laps
  build_tool subject subject
  ls -la "$TOOLS"; test -s "$TOOLS/laps.aot"; test -s "$TOOLS/subject.aot"
  (cd "$BASE/rules_dart" && bazel shutdown)
}
capture() {
  python3 "$HEAD/.optlab/gen_l1.py" "$W/ws" "$BASE/rules_dart" --layers 15
  cd "$W/ws"
  last 3 B build --noshow_progress "${X[@]}" //...
  B aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -40 "$RUNNER_TEMP/aq.err"; exit 1; }
  B info execution_root 2> /dev/null > "$RUNNER_TEMP/execroot"
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$(cat "$RUNNER_TEMP/execroot")" --out="$R" --mnemonics DartAnalyze | tee -a "$GITHUB_STEP_SUMMARY"
  B shutdown
}
S=(--armflag sess=--analysis-session-min-files=0 --armflag nosess=--analysis-session-files=0)
replay() {
  python3 "$REPLAY" run --name s9-300 --requests="$R" --execroot="$(cat "$RUNNER_TEMP/execroot")" --flag=--worker-timing --last=200 \
    --rounds=5 --budget=400 --arm sess="$TOOLS/laps.aot" --arm nosess="$TOOLS/laps.aot" "${S[@]}"
  say "first timing lines of nosess (T0: subject):"; grep -m3 ': timing ' optlab-out/s9-300.nosess.log | cut -c1-400 | tee -a "$GITHUB_STEP_SUMMARY" || true
}
profile() {
  sudo apt-get install -y -qq "linux-tools-$(uname -r)" strace > /dev/null 2>&1 || sudo apt-get install -y -qq linux-tools-azure strace > /dev/null 2>&1 || true
  sudo sysctl -q kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 || true
  local e; e=$(cat "$RUNNER_TEMP/execroot")
  for a in sess nosess; do
    python3 "$REPLAY" trace --name "strace-$a" --requests="$R" --execroot="$e" --flag=--worker-timing --last=200 --arm "$a=$TOOLS/laps.aot" "${S[@]}" || say "strace $a failed"
  done
  perf --version || return 0
  for a in sess nosess; do
    python3 "$REPLAY" perf --name "perf-$a" --requests="$R" --execroot="$e" --flag=--worker-timing --last=200 --arm "$a=$TOOLS/laps.aot" "${S[@]}" || say "perf $a failed"
  done
}
gc() {
  python3 "$REPLAY" run --name s9-gc --requests="$R" --execroot="$(cat "$RUNNER_TEMP/execroot")" --flag=--worker-timing --last=200 \
    --rounds=4 --budget=300 --arm nosess="$TOOLS/laps.aot" --arm sess="$TOOLS/laps.aot" --arm nosessng="$TOOLS/laps.aot" "${S[@]}" \
    --armflag nosessng=--analysis-session-files=0 --armvm nosessng=--new_gen_semi_max_size=64
}
tests() {
  cd "$BASE/rules_dart"; git apply "$HEAD/.optlab/patches/subject.patch"
  local q; q=$(bazel query --noshow_progress 'filter("analy|worker", tests(//dart/private/tools/...) except attr(tags, "manual", tests(//dart/private/tools/...)))' 2> /dev/null)
  echo "$q" | wc -l
  bazel test --noshow_progress --keep_going -- $q > "$OUT/tests.txt" 2>&1 || true
  git checkout -q -- .
  grep -E 'FAILED|^Executed|^ERROR|observed' "$OUT/tests.txt" | cut -c1-300 | tail -30 | tee -a "$GITHUB_STEP_SUMMARY"
  bazel shutdown
}
smoke setup
section capture capture smoke
section replay replay capture
section profile profile capture
section gc gc capture
section tests tests smoke
finish
