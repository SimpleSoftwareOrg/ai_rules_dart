#!/usr/bin/env bash
# L2, fifth agent, run s9p0 (summaries). Same as s9p0a, for DartAnalyzerSummary requests on top of #810 (p0.patch, lane 2's
# P0: a summary request's package config names only its own packages). Was run s9p0a: A short project root halves the opening of an analysis context (runs 49511242501, 49513888971).
# #862 (lane 3, p0a.patch from optlab/L3/h3-p0a) shrinks the same phase another way: a package config with only the staged
# packages. Do the two add up? Replay of the 200 deepest DartAnalyze requests of 1,000 one-file packages in 50 layers,
# one worker per arm and round, sessions off in every arm (--analysis-session-files=0):
#   nosess: main + #783 + lab flag (short2.patch), execroot project as today
#   short:  the same + --optlab-short-root=pid
#   p0a:    + #862
#   both:   + #862 + --optlab-short-root=pid
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900 SECTION_LIMIT=1500
W="$RUNNER_TEMP/ws"; R="$RUNNER_TEMP/req.json"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
setup() {
  python3 -m py_compile "$REPLAY" "$HEAD/.optlab/gen_l1.py"
  build_tool short2 short2
  build_tool both short2 p0
  ls -la "$TOOLS"; test -s "$TOOLS/short2.aot"; test -s "$TOOLS/both.aot"
  (cd "$BASE/rules_dart" && bazel shutdown)
}
capture() {
  python3 "$HEAD/.optlab/gen_l1.py" "$W/ws" "$BASE/rules_dart" --layers 50
  cd "$W/ws"
  last 3 B build --noshow_progress "${X[@]}" //...
  B aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -40 "$RUNNER_TEMP/aq.err"; exit 1; }
  B info execution_root 2> /dev/null > "$RUNNER_TEMP/execroot"
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$(cat "$RUNNER_TEMP/execroot")" --out="$R" --mnemonics DartAnalyzerSummary | tee -a "$GITHUB_STEP_SUMMARY"
  B shutdown
}
replay() {
  python3 "$REPLAY" run --name p0-sum-1000 --requests="$R" --execroot="$(cat "$RUNNER_TEMP/execroot")" --flag=--worker-timing \
    --last=200 --rounds=5 --budget=900 --arm base="$TOOLS/short2.aot" --arm short="$TOOLS/short2.aot" --arm p0="$TOOLS/both.aot" --arm both="$TOOLS/both.aot" \
    --armflag short=--optlab-short-root=pid --armflag both=--optlab-short-root=pid
}
smoke setup
section capture capture smoke
section replay replay capture
finish
