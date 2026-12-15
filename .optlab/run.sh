#!/usr/bin/env bash
# L2, third agent: one worker pool for summary and analyze requests (pool = links + onepool) against two (links = main + #783).
# app2: run 49486272636 found the 61k app's big API edit 41 % slower in one pool, as consumer_big_module.bazelrc caps
#   DartAnalyzeBig at 1 and the summary and analyze requests of the big packages then wait for one process. Here the pool
#   arm's consumer_big_module.bazelrc is what the proposal makes it: DartAnalyzeBig=2 (the two old caps summed), the
#   DartAnalyzerSummaryBig lines gone. Lint of core_big (20,000 files) + api_models (10,082) with it imported: cold lint
#   once per arm, then 8 alternating rounds of an API edit in api_models and 8 of a body edit in core_big; wall, peak RSS
#   sum of the workers, worker time.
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
  local c="$GITHUB_WORKSPACE/arm-pool/rules_dart/dart/consumer_big_module.bazelrc"
  sed -i -e '/DartAnalyzerSummaryBig/d' -e 's/--worker_max_instances=DartAnalyzeBig=1/--worker_max_instances=DartAnalyzeBig=2/' "$c"; grep -c DartAnalyzeBig=2 "$c"
  python3 "$HEAD/.optlab/gen_l1.py" "$W/links2" "$GITHUB_WORKSPACE/arm-links/rules_dart" --layers 2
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
  local a; for a in applinks apppool; do cp -r "$W/shared.cache" "$W/$a.cache"; done
  for a in applinks apppool; do echo "$a=$(O $a)"; done > "$RUNNER_TEMP/roots"; cat "$RUNNER_TEMP/roots"
}
fresh() { rm -rf "$W/$1.run"; cp -r "$W/$1.cache" "$W/$1.run"; }
start_sampler() { rm -f "$RUNNER_TEMP/$1.stop"; python3 "$L" sample "$OUT/samples-$1.tsv" "$RUNNER_TEMP/$1.stop" "$PH" $(cat "$RUNNER_TEMP/roots") & echo $! > "$RUNNER_TEMP/$1.pid"; }
stop_sampler() { touch "$RUNNER_TEMP/$1.stop"; wait "$(cat "$RUNNER_TEMP/$1.pid")" 2> /dev/null || true; }
app() {
  local a t0
  start_sampler app
  for a in links pool; do  # cold lint, once per arm
    cd "$W/app$a"; fresh "app$a"; echo "app-cold-$a" > "$PH"; t0=$SECONDS
    B build --noshow_progress --disk_cache="$W/app$a.run" "${X[@]}" "${T[@]}" //pkgs/core_big //pkgs/api_models > "$OUT/app-cold-$a.txt" 2>&1 || { tail -100 "$OUT/app-cold-$a.txt"; exit 1; }
    say "app cold lint, $a: $((SECONDS - t0)) s; $(pick processes "$OUT/app-cold-$a.txt" | tail -1)"
  done
  export PHASE="$PH" FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze TARGETS="//pkgs/core_big //pkgs/api_models"
  EDIT=pkgs/api_models/lib/src/d0/f0.dart BUDGET=400 python3 "$F" app-models-api api-edit 8 links="$W/applinks" pool="$W/apppool"
  EDIT=pkgs/core_big/lib/src/d0/f0.dart BUDGET=200 python3 "$F" app-big-body body-edit 8 links="$W/applinks" pool="$W/apppool"
  echo idle > "$PH"; sleep 2; stop_sampler app
  python3 "$L" pairs "$OUT/samples-app.tsv" links pool app-models-api; python3 "$L" pairs "$OUT/samples-app.tsv" links pool app-big-body
  python3 "$L" report "$OUT/samples-app.tsv" /nonexistent app-processes | pick -E "^\| (app-cold|phase|---)"
  for a in links pool; do (cd "$W/app$a" && B shutdown); done
}
smoke setup
section seed seed smoke
section app app seed
finish
