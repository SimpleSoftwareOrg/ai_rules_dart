#!/usr/bin/env bash
# L2, second agent: the life of the analyzer workers at 1,000 packages of one file in 50 layers, on main with 783 (links; main alone
# takes minutes per clean lint here). life1k: cold lint after a server start, then 12 edits in the same server; processes, RSS and CPU
# sampled, --worker-timing lines (sessions, store, replay). pool: clean lint with summary and analyze requests in one worker pool
# (links + onepool) against two pools, 2 rounds.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
F="$HEAD/.optlab/flow.py"; L="$HEAD/.optlab/life.py"; W="$RUNNER_TEMP/ws"; PH="$RUNNER_TEMP/phase"
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
O() { (cd "$W/$1" && B info output_base 2> /dev/null); }
setup() {
  arm links links; arm pool links onepool
  python3 "$HEAD/.optlab/gen_l1.py" "$W/links" "$GITHUB_WORKSPACE/arm-links/rules_dart" --layers 50
  python3 "$HEAD/.optlab/gen_l1.py" "$W/pool" "$GITHUB_WORKSPACE/arm-pool/rules_dart" --layers 50
}
seed() {
  (cd "$W/links"; B build --noshow_progress --disk_cache="$W/shared.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -60 "$OUT/seed.txt"; exit 1; }; B clean 2> /dev/null)
  cp -r "$W/shared.cache" "$W/links.cache"; cp -r "$W/shared.cache" "$W/pool.cache"
  { echo "links=$(O links)"; echo "pool=$(O pool)"; } > "$RUNNER_TEMP/roots"; cat "$RUNNER_TEMP/roots"
}
start_sampler() { rm -f "$RUNNER_TEMP/$1.stop"; python3 "$L" sample "$OUT/samples-$1.tsv" "$RUNNER_TEMP/$1.stop" "$PH" $(cat "$RUNNER_TEMP/roots") & echo $! > "$RUNNER_TEMP/$1.pid"; }
stop_sampler() { touch "$RUNNER_TEMP/$1.stop"; wait "$(cat "$RUNNER_TEMP/$1.pid")" 2> /dev/null || true; }
fresh() { rm -rf "$W/$1.run"; cp -r "$W/$1.cache" "$W/$1.run"; }
life1k() {
  start_sampler life1k
  cd "$W/links"; B shutdown; B clean 2> /dev/null; fresh links; rm -f "$(O links)"/bazel-workers/*.log
  echo cold > "$PH"; local t0=$SECONDS
  B build --noshow_progress --disk_cache="$W/links.run" "${X[@]}" "${T[@]}" //... > "$OUT/life1k-cold.txt" 2>&1 || { tail -80 "$OUT/life1k-cold.txt"; exit 1; }
  say "life1k cold lint: $((SECONDS - t0)) s; $(grep processes "$OUT/life1k-cold.txt" | tail -1)"
  KINDS="leaf-body mid-body mid-comment mid-api" FLAGS="--disk_cache=$W/links.run ${X[*]} ${T[*]}" python3 "$L" session "$W/links" 12 "$PH" life1k-session
  echo idle > "$PH"; sleep 3
  mkdir -p "$OUT/logs-life1k"; cp "$(O links)"/bazel-workers/*.log "$OUT/logs-life1k/" 2> /dev/null || true
  stop_sampler life1k; B shutdown
  python3 "$L" report "$OUT/samples-life1k.tsv" "$OUT/logs-life1k" life1k
  grep -h "session=" "$OUT"/logs-life1k/*DartAnalyze.log | head -5 | cut -c1-400 || true
}
pool() {
  start_sampler pool; echo ab > "$PH"
  FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=200 python3 "$F" pool-clean-1000 clean 2 links="$W/links" pool="$W/pool"
  stop_sampler pool
  python3 "$L" report "$OUT/samples-pool.tsv" /nonexistent pool-processes
  for a in links pool; do (cd "$W/$a" && B shutdown); done
}
smoke setup
section seed seed smoke
section life1k life1k seed
section pool pool seed
finish
