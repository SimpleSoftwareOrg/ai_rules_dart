#!/usr/bin/env bash
# L2, second agent: analyze sessions at 1,000 packages of one file in 50 layers, on main with 783 (links). Every analysis there
# counts more than 1,024 inputs (SDK and summaries included), so each opens a session, and in the last run 1 of 1,839 was used
# again. nosess: the same with --analysis-session-files=0 for DartAnalyze (sessions off). clean: clean lint, 3 alternating rounds,
# processes sampled. life: cold lint then 12 edits in one server for each arm, processes sampled, --worker-timing lines.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
F="$HEAD/.optlab/flow.py"; L="$HEAD/.optlab/life.py"; W="$RUNNER_TEMP/ws"; PH="$RUNNER_TEMP/phase"
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
O() { (cd "$W/$1" && B info output_base 2> /dev/null); }
setup() {
  arm links links
  python3 "$HEAD/.optlab/gen_l1.py" "$W/links" "$GITHUB_WORKSPACE/arm-links/rules_dart" --layers 50
  python3 "$HEAD/.optlab/gen_l1.py" "$W/nosess" "$GITHUB_WORKSPACE/arm-links/rules_dart" --layers 50
  echo "build --worker_extra_flag=DartAnalyze=--analysis-session-files=0" >> "$W/nosess/.bazelrc"
}
seed() {
  (cd "$W/links"; B build --noshow_progress --disk_cache="$W/shared.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -60 "$OUT/seed.txt"; exit 1; }; B clean 2> /dev/null)
  cp -r "$W/shared.cache" "$W/links.cache"; cp -r "$W/shared.cache" "$W/nosess.cache"
  { echo "links=$(O links)"; echo "nosess=$(O nosess)"; } > "$RUNNER_TEMP/roots"; cat "$RUNNER_TEMP/roots"
}
start_sampler() { rm -f "$RUNNER_TEMP/$1.stop"; python3 "$L" sample "$OUT/samples-$1.tsv" "$RUNNER_TEMP/$1.stop" "$PH" $(cat "$RUNNER_TEMP/roots") & echo $! > "$RUNNER_TEMP/$1.pid"; }
stop_sampler() { touch "$RUNNER_TEMP/$1.stop"; wait "$(cat "$RUNNER_TEMP/$1.pid")" 2> /dev/null || true; }
fresh() { rm -rf "$W/$1.run"; cp -r "$W/$1.cache" "$W/$1.run"; }
life() {  # ARM
  local a=$1 t0
  start_sampler "life-$a"
  cd "$W/$a"; B shutdown; B clean 2> /dev/null; fresh "$a"; rm -f "$(O "$a")"/bazel-workers/*.log
  echo cold > "$PH"; t0=$SECONDS
  B build --noshow_progress --disk_cache="$W/$a.run" "${X[@]}" "${T[@]}" //... > "$OUT/life-$a-cold.txt" 2>&1 || { tail -80 "$OUT/life-$a-cold.txt"; exit 1; }
  say "life $a cold lint: $((SECONDS - t0)) s; $(grep processes "$OUT/life-$a-cold.txt" | tail -1)"
  KINDS="leaf-body mid-api mid-comment" FLAGS="--disk_cache=$W/$a.run ${X[*]} ${T[*]}" python3 "$L" session "$W/$a" 9 "$PH" "life-$a-session"
  echo idle > "$PH"; sleep 3
  mkdir -p "$OUT/logs-$a"; cp "$(O "$a")"/bazel-workers/*.log "$OUT/logs-$a/" 2> /dev/null || true
  say "lock files of the sessions: $(ls -d /tmp/rules_dart_analyze/* 2> /dev/null | wc -l)"
  stop_sampler "life-$a"; B shutdown
  python3 "$L" report "$OUT/samples-life-$a.tsv" "$OUT/logs-$a" "life-$a"
}
life_links() { life links; }
life_nosess() { life nosess; }
clean() {
  start_sampler clean; echo ab > "$PH"
  FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=420 python3 "$F" sessions-clean-1000 clean 3 links="$W/links" nosess="$W/nosess"
  stop_sampler clean
  python3 "$L" report "$OUT/samples-clean.tsv" /nonexistent clean-processes
  for a in links nosess; do (cd "$W/$a" && B shutdown); done
}
smoke setup
section seed seed smoke
section clean clean seed
section life_links life_links seed
section life_nosess life_nosess seed
finish
