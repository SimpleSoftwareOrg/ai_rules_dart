#!/usr/bin/env bash
# L2, third agent. 300 one-file packages in 15 layers, on main with #783 (links), lint aspect with the analyze group only.
# firstedit: what the first "mid-body" edit of life.py re-ran (~400 actions at 300 and 1,000): the old edit appends
#   `int optlab() { return N; }`, so its first round adds a public function; execution log + hashes of bazel-bin per edit.
# pool300: summary and analyze requests in one worker pool (links + onepool) against two pools (links): clean lint, 8
#   alternating rounds, peak RSS sum of the workers per round (sampler), worker time; outputs compared after the last round.
# flags: which of the user's flags still act on summary requests in one pool: --worker_extra_flag and --worker_max_instances
#   by the spawn's mnemonic (DartAnalyzerSummary) or the pool's (DartAnalyze); worker logs and requests per log.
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
  python3 "$HEAD/.optlab/gen_l1.py" "$W/links" "$GITHUB_WORKSPACE/arm-links/rules_dart" --layers 15
  python3 "$HEAD/.optlab/gen_l1.py" "$W/pool" "$GITHUB_WORKSPACE/arm-pool/rules_dart" --layers 15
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
firstedit() {
  cd "$W/links"; fresh links
  B build --noshow_progress --disk_cache="$W/links.run" "${X[@]}" "${T[@]}" //... > "$OUT/fe-cold.txt" 2>&1 || { tail -100 "$OUT/fe-cold.txt"; exit 1; }
  pick processes "$OUT/fe-cold.txt" | tail -1
  FLAGS="--disk_cache=$W/links.run ${X[*]} ${T[*]}" python3 "$HEAD/.optlab/edits.py" "$W/links" firstedit noop fn_oneline fn_oneline fn_oneline api body body
  B clean 2> /dev/null; B shutdown
}
pool300() {
  start_sampler pool300
  PHASE="$PH" FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=520 python3 "$F" pool300 clean 8 links="$W/links" pool="$W/pool"
  echo idle > "$PH"; sleep 2; stop_sampler pool300
  python3 "$L" pairs "$OUT/samples-pool300.tsv" links pool pool300
  python3 "$L" report "$OUT/samples-pool300.tsv" /nonexistent pool300-processes
  local a
  for a in links pool; do (cd "$W/$a"/bazel-bin && find . -type f ! -name '*.layout' ! -path '*.proj/*' ! -name '*.params' ! -name '*.sh' | sort | xargs sha256sum) > "$OUT/outputs-$a.txt"; (cd "$W/$a" && B shutdown); done
  say "outputs after the last clean lint: links $(wc -l < "$OUT/outputs-links.txt") files, pool $(wc -l < "$OUT/outputs-pool.txt"), $(diff "$OUT/outputs-links.txt" "$OUT/outputs-pool.txt" | grep -c '^[<>]' || true) lines differ"
}
flagrun() { # NAME FLAG...: clean lint of the pool arm from a fresh server; worker logs, requests by mode per log
  local n=$1 t0; shift
  cd "$W/pool"; B clean 2> /dev/null || true; B shutdown; fresh pool; rm -f "$(O pool)"/bazel-workers/*.log; t0=$SECONDS
  B build --noshow_progress --disk_cache="$W/pool.run" "${X[@]}" "$@" //... > "$OUT/flags-$n.txt" 2>&1 || { tail -100 "$OUT/flags-$n.txt"; exit 1; }
  python3 - "$(O pool)/bazel-workers" "$n" "$((SECONDS - t0))" "$(pick processes "$OUT/flags-$n.txt" | tail -1)" <<'PY' | tee -a "$GITHUB_STEP_SUMMARY"
import collections, glob, re, sys
rows = []
for f in sorted(glob.glob(sys.argv[1] + "/worker-*.log")):
    modes = collections.Counter(m for l in open(f, errors="replace") for m in re.findall(r"timing .*?mode=(\w+)", l))
    rows.append(f"{f.rsplit('/', 1)[1]} {dict(modes)}")
print(f"- {sys.argv[2]} ({sys.argv[3]} s, {sys.argv[4]}): {len(rows)} worker logs: " + "; ".join(rows))
PY
}
flags() {
  flagrun both "${T[@]}"
  flagrun extra-summary-only --worker_extra_flag=DartAnalyzerSummary=--worker-timing
  flagrun extra-analyze-only --worker_extra_flag=DartAnalyze=--worker-timing
  flagrun max-summary-1 "${T[@]}" --worker_max_instances=DartAnalyzerSummary=1
  flagrun max-analyze-1 "${T[@]}" --worker_max_instances=DartAnalyze=1
  B shutdown
}
smoke setup
section seed seed smoke
section firstedit firstedit seed
section pool300 pool300 seed
section flags flags seed
finish
