#!/usr/bin/env bash
# L2, third agent: one worker pool for summary and analyze requests (pool = links + onepool) against two (links = main + #783).
# cap: a machine with more cores than workers. On 4 CPUs, two pools capped at 2 each (links2) against one pool capped at
#   2 (pool2, what Bazel's default of 4 per pool does on 8+ cores) and at 4 (pool4, the old two caps summed): clean lint,
#   300 one-file packages, 6 alternating rounds, peak RSS sum of the workers.
# app: the 61k-file app's pure-Dart big packages (core_big 20,000 files depends on api_models 10,082), lint of both with
#   consumer_big_module.bazelrc imported (DartAnalyzeBig=1 and DartAnalyzerSummaryBig=1: one process each; in one pool the
#   summary line goes dead and big summary and big analyze requests share one process): cold lint once per arm, then
#   6 alternating rounds of an API edit in api_models and 6 of a body edit in core_big; wall, peak RSS sum, worker time.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=900
F="$HEAD/.optlab/flow.py"; L="$HEAD/.optlab/life.py"; W="$RUNNER_TEMP/ws"; PH="$RUNNER_TEMP/phase"; mkdir -p "$W"
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing
   --worker_extra_flag=DartAnalyzerSummaryBig=--worker-timing --worker_extra_flag=DartAnalyzeBig=--worker-timing)
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
O() { (cd "$W/$1" && B info output_base 2> /dev/null); }
setup() {
  arm links links; arm pool links onepool
  python3 "$HEAD/.optlab/gen_l1.py" "$W/links2" "$GITHUB_WORKSPACE/arm-links/rules_dart" --layers 15
  echo "common --worker_max_instances=DartAnalyzerSummary=2 --worker_max_instances=DartAnalyze=2" >> "$W/links2/.bazelrc"
  python3 "$HEAD/.optlab/gen_l1.py" "$W/pool2" "$GITHUB_WORKSPACE/arm-pool/rules_dart" --layers 15
  echo "common --worker_max_instances=DartAnalyze=2" >> "$W/pool2/.bazelrc"
  python3 "$HEAD/.optlab/gen_l1.py" "$W/pool4" "$GITHUB_WORKSPACE/arm-pool/rules_dart" --layers 15
  echo "common --worker_max_instances=DartAnalyze=4" >> "$W/pool4/.bazelrc"
  python3 -m py_compile "$F" "$L"
  cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/.bazelversion"
  (cd "$BASE/rules_dart/tools"; last 2 bazel --output_base="$RUNNER_TEMP/tooling" run --noshow_progress //perf:bench -- generate --profile=app61k --repo="$GITHUB_WORKSPACE/arm-links" --out="$W/gen"
   bazel --output_base="$RUNNER_TEMP/tooling" shutdown)
  local a
  for a in links pool; do
    cp -a "$W/gen" "$W/app$a"
    (cd "$W/app$a"; { grep -rlF "$GITHUB_WORKSPACE/arm-links" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$GITHUB_WORKSPACE/arm-links#$GITHUB_WORKSPACE/arm-$a#g"
     echo "import $GITHUB_WORKSPACE/arm-$a/rules_dart/dart/consumer_big_module.bazelrc" >> .bazelrc; grep -c "arm-$a" MODULE.bazel .bazelrc)
  done
  rm -rf "$W/gen"; ls "$W/applinks/pkgs/api_models/lib/src/d0/f0.dart" "$W/applinks/pkgs/core_big/lib/src/d0/f0.dart"
}
seed() {  # the tools (same sources in all arms) into one disk cache, copied per workspace
  (cd "$W/links2"; B build --noshow_progress --disk_cache="$W/shared.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed.txt" 2>&1 || { tail -100 "$OUT/seed.txt"; exit 1; }
   pick processes "$OUT/seed.txt" | tail -1; B clean 2> /dev/null; B shutdown)
  local a; for a in links2 pool2 pool4 applinks apppool; do cp -r "$W/shared.cache" "$W/$a.cache"; done
  for a in links2 pool2 pool4 applinks apppool; do echo "$a=$(O $a)"; done > "$RUNNER_TEMP/roots"; cat "$RUNNER_TEMP/roots"
}
fresh() { rm -rf "$W/$1.run"; cp -r "$W/$1.cache" "$W/$1.run"; }
start_sampler() { rm -f "$RUNNER_TEMP/$1.stop"; python3 "$L" sample "$OUT/samples-$1.tsv" "$RUNNER_TEMP/$1.stop" "$PH" $(cat "$RUNNER_TEMP/roots") & echo $! > "$RUNNER_TEMP/$1.pid"; }
stop_sampler() { touch "$RUNNER_TEMP/$1.stop"; wait "$(cat "$RUNNER_TEMP/$1.pid")" 2> /dev/null || true; }
cap() {
  start_sampler cap
  PHASE="$PH" FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=300 python3 "$F" cap clean 6 links2="$W/links2" pool2="$W/pool2" pool4="$W/pool4"
  echo idle > "$PH"; sleep 2; stop_sampler cap
  python3 "$L" pairs "$OUT/samples-cap.tsv" links2 pool2 cap; python3 "$L" pairs "$OUT/samples-cap.tsv" links2 pool4 cap
  local a; for a in links2 pool2 pool4; do (cd "$W/$a" && B shutdown); done
}
app() {
  local a t0
  start_sampler app
  for a in links pool; do  # cold lint, once per arm
    cd "$W/app$a"; fresh "app$a"; echo "app-cold-$a" > "$PH"; t0=$SECONDS
    B build --noshow_progress --disk_cache="$W/app$a.run" "${X[@]}" "${T[@]}" //pkgs/core_big //pkgs/api_models > "$OUT/app-cold-$a.txt" 2>&1 || { tail -100 "$OUT/app-cold-$a.txt"; exit 1; }
    say "app cold lint, $a: $((SECONDS - t0)) s; $(pick processes "$OUT/app-cold-$a.txt" | tail -1)"
  done
  export PHASE="$PH" FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze TARGETS="//pkgs/core_big //pkgs/api_models"
  EDIT=pkgs/api_models/lib/src/d0/f0.dart BUDGET=330 python3 "$F" app-models-api api-edit 6 links="$W/applinks" pool="$W/apppool"
  EDIT=pkgs/core_big/lib/src/d0/f0.dart BUDGET=150 python3 "$F" app-big-body body-edit 6 links="$W/applinks" pool="$W/apppool"
  echo idle > "$PH"; sleep 2; stop_sampler app
  python3 "$L" pairs "$OUT/samples-app.tsv" links pool app-models-api; python3 "$L" pairs "$OUT/samples-app.tsv" links pool app-big-body
  python3 "$L" report "$OUT/samples-app.tsv" /nonexistent app-processes | pick -E "^\| (app-cold|phase|---)"
  for a in links pool; do (cd "$W/app$a" && B shutdown); done
}
smoke setup
section seed seed smoke
section cap cap seed
section app app seed
finish
