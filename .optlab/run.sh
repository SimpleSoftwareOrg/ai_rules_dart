#!/usr/bin/env bash
# L2, fifth agent, run s9short. Run s9why (49507827753) found that an analysis without a session spends +77 % in the
# analyzer's AnalysisContextCollectionImpl constructor (4.75 against 2.68 s over 200 requests, +20 % wall), the rest equal; perf
# puts the extra in path string work (package config parse, Context.normalize, isWithin). Is it the project's path, which
# lies in the execroot (long, deep) without a session and in /tmp/rules_dart_analyze/<16 hex>.0 with one?
# short.patch = laps.patch + lab startup flag --optlab-short-root=DIR|pid: an analysis without a session lays its project
# out under DIR (pid: <tmp>/rda.<pid>) and prints the request's paths, as a session does.
# replay: nosess (execroot) / short (/tmp/rda.pid) / long (/tmp + 125 characters, depth 2) / deep (/tmp + 15 levels of
# one letter) / sess (a new session per request). bazel: clean lint of 300 one-file packages, laps against short (flag set
# in .bazelrc for DartAnalyze), every round from a copy of a seeded disk cache, then outputs compared.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900 SECTION_LIMIT=1100
W="$RUNNER_TEMP/ws"; R="$RUNNER_TEMP/req.json"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
setup() {
  python3 -m py_compile "$REPLAY" "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/flow.py"
  build_tool short short
  ls -la "$TOOLS"; test -s "$TOOLS/short.aot"
  (cd "$BASE/rules_dart" && bazel shutdown)
  arm laps laps; arm short short
  python3 "$HEAD/.optlab/gen_l1.py" "$W/laps" "$GITHUB_WORKSPACE/arm-laps/rules_dart" --layers 15
  python3 "$HEAD/.optlab/gen_l1.py" "$W/short" "$GITHUB_WORKSPACE/arm-short/rules_dart" --layers 15
  echo "build --worker_extra_flag=DartAnalyze=--optlab-short-root=pid" >> "$W/short/.bazelrc"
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
LONG="/tmp/$(printf 'x%.0s' $(seq 1 125))"; DEEP="/tmp/a/b/c/d/e/f/g/h/i/j/k/l/m/n/o"
replay() {
  say "project dirs: execroot $(cat "$RUNNER_TEMP/execroot") (+ /_optlab/<arm>/bazel-out/k8-fastbuild/bin/lN/pN_M), long ${#LONG} characters, deep $DEEP"
  python3 "$REPLAY" run --name short-300 --requests="$R" --execroot="$(cat "$RUNNER_TEMP/execroot")" --flag=--worker-timing --last=200 \
    --rounds=6 --budget=480 --arm nosess="$TOOLS/short.aot" --arm short="$TOOLS/short.aot" --arm long="$TOOLS/short.aot" \
    --arm deep="$TOOLS/short.aot" --arm sess="$TOOLS/short.aot" \
    --armflag nosess=--analysis-session-files=0 \
    --armflag short=--analysis-session-files=0 --armflag short=--optlab-short-root=pid \
    --armflag long=--analysis-session-files=0 --armflag "long=--optlab-short-root=$LONG" \
    --armflag deep=--analysis-session-files=0 --armflag "deep=--optlab-short-root=$DEEP" \
    --armflag sess=--analysis-session-min-files=0
}
seed() {
  local a
  for a in laps short; do
    (cd "$W/$a"; last 2 B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0; B clean 2> /dev/null; B shutdown)
  done
}
bazel_ab() {
  FLAGS="--disk_cache={ws}.run --worker_extra_flag=DartAnalyze=--worker-timing" WTIME=1 GROUPS_=+dart_analyze BUDGET=600 \
    python3 "$HEAD/.optlab/flow.py" short-clean-300 clean 8 laps="$W/laps" short="$W/short"
  local a
  for a in laps short; do
    (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/$a.run" "${X[@]}" //... > "$OUT/final-$a.txt" 2>&1 || { tail -50 "$OUT/final-$a.txt"; exit 1; }
     cd bazel-bin; find . \( -name '*.analyzed' -o -name '*.sum' -o -name '*.unused_inputs' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"; cd ..; B shutdown)
  done
  say "outputs: $(wc -l < "$OUT/outputs-laps.txt") files, $(diff "$OUT/outputs-laps.txt" "$OUT/outputs-short.txt" | grep -c '^[<>]' || true) lines differ"
  ls /tmp | grep -c '^rda\.' || true
}
smoke setup
section capture capture smoke
section replay replay capture
section seed seed smoke
section bazel_ab bazel_ab seed
finish
