#!/usr/bin/env bash
# L2, third agent. One worker pool for summary and analyze requests (links + onepool) against two pools (links, i.e. main with
# #783), at 1,000 one-file packages in 50 layers: clean lint, 5 alternating rounds, peak RSS sum of the workers per round
# (sampler), worker time; outputs compared after the last round. (300 packages: run 49480674397.)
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
  python3 -m py_compile "$F" "$L" "$HEAD/.optlab/edits.py"
}
seed() {  # the tools (same sources in both arms) into one disk cache, copied per arm
  (cd "$W/links"; B build --noshow_progress --disk_cache="$W/shared.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }
   pick processes "$OUT/seed.txt" | tail -1; B clean 2> /dev/null)
  cp -r "$W/shared.cache" "$W/links.cache"; cp -r "$W/shared.cache" "$W/pool.cache"
  { echo "links=$(O links)"; echo "pool=$(O pool)"; } > "$RUNNER_TEMP/roots"; cat "$RUNNER_TEMP/roots"
}
fresh() { rm -rf "$W/$1.run"; cp -r "$W/$1.cache" "$W/$1.run"; }
start_sampler() { rm -f "$RUNNER_TEMP/$1.stop"; python3 "$L" sample "$OUT/samples-$1.tsv" "$RUNNER_TEMP/$1.stop" "$PH" $(cat "$RUNNER_TEMP/roots") & echo $! > "$RUNNER_TEMP/$1.pid"; }
stop_sampler() { touch "$RUNNER_TEMP/$1.stop"; wait "$(cat "$RUNNER_TEMP/$1.pid")" 2> /dev/null || true; }
pool1000() {
  start_sampler pool1000
  PHASE="$PH" FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=840 python3 "$F" pool1000 clean 5 links="$W/links" pool="$W/pool"
  echo idle > "$PH"; sleep 2; stop_sampler pool1000
  python3 "$L" pairs "$OUT/samples-pool1000.tsv" links pool pool1000
  python3 "$L" report "$OUT/samples-pool1000.tsv" /nonexistent pool1000-processes
  local a
  for a in links pool; do (cd "$W/$a"/bazel-bin && find . -type f ! -name '*.layout' ! -path '*.proj/*' ! -name '*.params' ! -name '*.sh' | sort | xargs sha256sum) > "$OUT/outputs-$a.txt"; (cd "$W/$a" && B shutdown); done
  say "outputs after the last clean lint: links $(wc -l < "$OUT/outputs-links.txt") files, pool $(wc -l < "$OUT/outputs-pool.txt"), $(diff "$OUT/outputs-links.txt" "$OUT/outputs-pool.txt" | grep -c '^[<>]' || true) lines differ"
}
smoke setup
section seed seed smoke
section pool1000 pool1000 seed
finish
