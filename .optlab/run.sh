#!/usr/bin/env bash
# L2, second agent, run 2: the life of the analysis and lint workers under Bazel, main, 300 packages of one file in 15 layers.
#  life300:  cold lint after a server start (tools from a disk cache), then 32 edits in the same server (leaf body, middle body,
#            comment only, API of the lowest layer, in turn); processes, RSS, CPU sampled every 0.5 s; --worker-timing lines.
#  count:    clean lint with 1, 2 and 4 workers per mnemonic (4 CPUs).
#  onepool:  summary and analyze requests in one worker pool (worker-key-mnemonic), against two pools as on main.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
F="$HEAD/.optlab/flow.py"; L="$HEAD/.optlab/life.py"; W="$RUNNER_TEMP/ws"; PH="$RUNNER_TEMP/phase"
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
O() { (cd "$W/$1" && B info output_base 2> /dev/null); }

setup() {
  arm onepool onepool
  python3 "$HEAD/.optlab/gen_l1.py" "$W/main" "$BASE/rules_dart" --layers 15
  python3 "$HEAD/.optlab/gen_l1.py" "$W/onepool" "$GITHUB_WORKSPACE/arm-onepool/rules_dart" --layers 15
}

# The tools are the same in both arms (the patch touches two .bzl files): one seed, copied.
seed() {
  (cd "$W/main"; B build --noshow_progress --disk_cache="$W/shared.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -60 "$OUT/seed.txt"; exit 1; }
   grep -E 'processes' "$OUT/seed.txt" || true; B clean 2> /dev/null)
  cp -r "$W/shared.cache" "$W/main.cache"; cp -r "$W/shared.cache" "$W/onepool.cache"; du -sh "$W/shared.cache"
  echo "main=$(O main)" > "$RUNNER_TEMP/roots"; echo "onepool=$(O onepool)" >> "$RUNNER_TEMP/roots"; cat "$RUNNER_TEMP/roots"
}

start_sampler() { rm -f "$RUNNER_TEMP/$1.stop"; python3 "$L" sample "$OUT/samples-$1.tsv" "$RUNNER_TEMP/$1.stop" "$PH" $(cat "$RUNNER_TEMP/roots") & echo $! > "$RUNNER_TEMP/$1.pid"; }
stop_sampler() { touch "$RUNNER_TEMP/$1.stop"; wait "$(cat "$RUNNER_TEMP/$1.pid")" 2> /dev/null || true; }
fresh() { rm -rf "$W/$1.run"; cp -r "$W/$1.cache" "$W/$1.run"; }

life300() {
  start_sampler life300
  cd "$W/main"; B shutdown; B clean 2> /dev/null; fresh main; rm -f "$(O main)"/bazel-workers/*.log
  echo cold > "$PH"; local t0=$SECONDS
  B build --noshow_progress --disk_cache="$W/main.run" "${X[@]}" "${T[@]}" //... > "$OUT/life300-cold.txt" 2>&1 || { tail -80 "$OUT/life300-cold.txt"; exit 1; }
  say "life300 cold lint: $((SECONDS - t0)) s; $(grep processes "$OUT/life300-cold.txt" | tail -1)"
  FLAGS="--disk_cache=$W/main.run ${X[*]} ${T[*]}" python3 "$L" session "$W/main" 32 "$PH" life300-session
  echo idle > "$PH"; sleep 3
  mkdir -p "$OUT/logs-life300"; cp "$(O main)"/bazel-workers/*.log "$OUT/logs-life300/" 2> /dev/null || true
  stop_sampler life300
  python3 "$L" report "$OUT/samples-life300.tsv" "$OUT/logs-life300" life300
}

count() {
  local n t0 s
  start_sampler count
  cd "$W/main"
  for n in 1 2 4 1 2 4; do
    B clean 2> /dev/null; fresh main; echo "clean-w$n" > "$PH"; t0=$(date +%s.%N)
    B build --noshow_progress --disk_cache="$W/main.run" "${X[@]}" "${T[@]}" --worker_max_instances=DartAnalyzerSummary=$n --worker_max_instances=DartAnalyze=$n //... > "$OUT/count-$n.txt" 2>&1 || { tail -80 "$OUT/count-$n.txt"; exit 1; }
    s=$(python3 -c "import time; print(f'{time.time() - $t0:.1f}')")
    say "clean lint, $n workers per mnemonic: $s s; $(grep processes "$OUT/count-$n.txt" | tail -1)"
  done
  echo idle > "$PH"; B clean 2> /dev/null; stop_sampler count
  python3 "$L" report "$OUT/samples-count.tsv" /nonexistent count
}

onepool() {
  start_sampler onepool
  echo ab > "$PH"
  FLAGS="--disk_cache={ws}.run ${T[*]}" COUNT="DartAnalyzerSummary DartAnalyze" GROUPS_=+dart_analyze BUDGET=300 python3 "$F" onepool-clean-300 clean 4 main="$W/main" onepool="$W/onepool"
  # A warm session in each: 8 edits, worker processes and their requests.
  local a
  for a in main onepool; do
    echo "session" > "$PH"; rm -f "$(O "$a")"/bazel-workers/*.log
    FLAGS="--disk_cache=$W/$a.run ${X[*]} ${T[*]}" python3 "$L" session "$W/$a" 8 "$PH" "onepool-session-$a"
    mkdir -p "$OUT/logs-onepool-$a"; cp "$(O "$a")"/bazel-workers/*.log "$OUT/logs-onepool-$a/" 2> /dev/null || true
    python3 "$L" report /dev/null "$OUT/logs-onepool-$a" "onepool-$a" || true
  done
  stop_sampler onepool
  python3 "$L" report "$OUT/samples-onepool.tsv" /nonexistent onepool-processes
  for a in main onepool; do (cd "$W/$a" && B shutdown); done
}

smoke setup
section seed seed smoke
section life300 life300 seed
section count count seed
section onepool onepool seed
finish
