#!/usr/bin/env bash
# L2, fifth agent, run s9stack: run s9bazel (49513888971) again on top of #810 (p0) and #862 (p0a), both in both arms.
# Does sessions off for small packages + the short root still save the memory at no time cost once the package configs are small?
# Was run s9bazel: Through Bazel at 1,000 one-file packages in 50 layers (every analysis has more than 1,024
# inputs, so each opens a session nobody reuses): clean lint, alternating rounds, peak RSS sum of the analyzer workers.
#   links:  main + #783 (laps.patch), as shipped: sessions on
#   (sessions off alone, run 49475701059: memory -46 %, time +3.4 %)
#   short:  short.patch, sessions off and the project laid out under <tmp>/rda.<pid> (--optlab-short-root=pid)
# Outputs compared after the last round.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=600 SECTION_LIMIT=1500
F="$HEAD/.optlab/flow.py"; L="$HEAD/.optlab/life.py"; W="$RUNNER_TEMP/ws"; PH="$RUNNER_TEMP/phase"
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
O() { (cd "$W/$1" && B info output_base 2> /dev/null); }
setup() {
  python3 -m py_compile "$F" "$L" "$HEAD/.optlab/gen_l1.py"
  arm laps laps p0 p0a; arm short short2 p0 p0a
  python3 "$HEAD/.optlab/gen_l1.py" "$W/links" "$GITHUB_WORKSPACE/arm-laps/rules_dart" --layers 50
  python3 "$HEAD/.optlab/gen_l1.py" "$W/short" "$GITHUB_WORKSPACE/arm-short/rules_dart" --layers 50
  printf '%s\n' "build --worker_extra_flag=DartAnalyze=--analysis-session-files=0" "build --worker_extra_flag=DartAnalyze=--optlab-short-root=pid" >> "$W/short/.bazelrc"
}
seed() {
  local a
  for a in links short; do
    (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 || { tail -100 "$OUT/seed-$a.txt"; exit 1; }
     grep -E '[0-9] process' "$OUT/seed-$a.txt" | tail -1 || true; B clean 2> /dev/null; B shutdown)
  done
  { echo "links=$(O links)"; echo "short=$(O short)"; } > "$RUNNER_TEMP/roots"; cat "$RUNNER_TEMP/roots"
}
start_sampler() { rm -f "$RUNNER_TEMP/$1.stop"; python3 "$L" sample "$OUT/samples-$1.tsv" "$RUNNER_TEMP/$1.stop" "$PH" $(cat "$RUNNER_TEMP/roots") & echo $! > "$RUNNER_TEMP/$1.pid"; }
stop_sampler() { touch "$RUNNER_TEMP/$1.stop"; wait "$(cat "$RUNNER_TEMP/$1.pid")" 2> /dev/null || true; }
clean1000() {
  start_sampler c
  PHASE="$PH" FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=900 python3 "$F" s9-1000 clean 4 links="$W/links" short="$W/short"
  echo idle > "$PH"; sleep 2; stop_sampler c
  python3 "$L" pairs "$OUT/samples-c.tsv" links short s9-1000 || true
  local a
  for a in links short; do
    (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/$a.run" "${X[@]}" "${T[@]}" //... > "$OUT/final-$a.txt" 2>&1 || { tail -50 "$OUT/final-$a.txt"; exit 1; }
     cd bazel-bin; find . \( -name '*.analyzed' -o -name '*.sum' -o -name '*.unused_inputs' -o -name '*.digest' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"; cd ..; B shutdown)
  done
  say "outputs: links $(wc -l < "$OUT/outputs-links.txt") files; short differs in $(diff "$OUT/outputs-links.txt" "$OUT/outputs-short.txt" | grep -c '^[<>]' || true) lines"
  say "rda folders left in /tmp: $(ls /tmp | grep -c '^rda\.' || true)"
}
smoke setup
section seed seed smoke
section clean1000 clean1000 seed
finish
