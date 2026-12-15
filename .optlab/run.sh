#!/usr/bin/env bash
# L3 h5: what is left of the square after #862 and #863 (arm both = all7 + p0a + paths + subj), same method as h1:
# per-request fits at 300 and 1,000 libraries and perf of the deepest and shallowest requests at 1,000.
# (h1 header:) where the square of a cold lint comes from. gen_l1 workspaces (20 one-file packages per layer, fan-in 3) of 5/15/30/50
# layers = 100/300/600/1,000 libraries; one clean lint (+dart_analyze, tools from a disk cache) each on main and on lane 2's
# stacked tree (all7 = 760 asp, 783 links, 802 s1, 810 p0, 812 fa, 821 b1, 822 s3); main at 1,000 is L2's T1 (550.7 s).
# Both arms carry `subj`: the --worker-timing line names the request's output and counts its inputs and summaries (diagnostics).
# Per run: wall, phases, critical path, CPU of server / sandboxed / workers, per-request time against the closure, aquery counts.
# Then perf of the deepest and shallowest requests of all7 at 1,000, replayed in one worker.
set -euo pipefail
export SECTION_LIMIT=1100 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export EXTRA="--remote_download_outputs=all"
W="$RUNNER_TEMP/ws"; S="$HEAD/.optlab/scale.py"; SC="$OUT/scale"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx3g "$@"; }
declare -A RD=([both]="$GITHUB_WORKSPACE/arm-both/rules_dart")

setup() {
  python3 -m py_compile "$S" "$HEAD/.optlab/replay.py" "$HEAD/.optlab/fold.py" "$HEAD/.optlab/gen_l1.py"
  arm both asp links s1 p0 fa b1 s3 p0a paths subj
  local a l
  for a in both; do
    python3 "$HEAD/.optlab/gen_l1.py" "$W/seed-$a" "${RD[$a]}" --layers 1
    for l in 15 50; do python3 "$HEAD/.optlab/gen_l1.py" "$W/$a-$l" "${RD[$a]}" --layers "$l"; done
  done
  ls "$W"
}
seed() {  # the tools of each arm into its disk cache: a lint of one package
  local a
  for a in both; do
    (cd "$W/seed-$a"; B build --noshow_progress --disk_cache="$W/$a.cache" "${X[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 || { tail -100 "$OUT/seed-$a.txt"; exit 1; }
     pick processes "$OUT/seed-$a.txt" | tail -1; B shutdown)
    du -sh "$W/$a.cache"
  done
}
one() { python3 "$S" run "$1-$2" "$W/$1-$2" "$W/$1.cache"; (cd "$W/$1-$2" && B shutdown); }
scale_both() { local l; for l in 15 50; do one both "$l"; done; python3 "$S" table; }
perfrun() {
  (sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") > "$OUT/apt.log" 2>&1 || { tail -20 "$OUT/apt.log"; echo "perf install failed"; return 1; }
  sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0; perf --version
  local E R tool
  E=$(cat "$SC/both-50.execroot"); R="$RUNNER_TEMP/req-both-50.json"
  python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq-both-50.json" --execroot="$E" --out="$R" | tee -a "$GITHUB_STEP_SUMMARY"
  tool=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["launch"][-1])' "$R"); echo "tool $tool"
  local P=(--requests="$R" --execroot="$E" --flag=--worker-timing --arm "both=$E/$tool")
  python3 "$REPLAY" perf --name perf-sum-deep "${P[@]}" --mnemonics=DartAnalyzerSummary --last=100
  python3 "$REPLAY" perf --name perf-sum-shallow "${P[@]}" --mnemonics=DartAnalyzerSummary --limit=100
  python3 "$REPLAY" perf --name perf-an-deep "${P[@]}" --mnemonics=DartAnalyze --last=100
  python3 "$REPLAY" perf --name perf-an-shallow "${P[@]}" --mnemonics=DartAnalyze --limit=100
  local n; for n in sum-deep sum-shallow an-deep an-shallow; do echo "$n: $(grep -c ': timing' "optlab-out/perf-$n.log" || true) timed requests, totals $(grep -o 'total=[0-9]*' "optlab-out/perf-$n.log" | cut -d= -f2 | awk '{s+=$1} END {print s}') ms"; done
}

smoke setup
section seed seed smoke
section scale_both scale_both seed
section perf perfrun scale_both
finish
