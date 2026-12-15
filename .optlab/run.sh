#!/usr/bin/env bash
# L2, seventh agent, runs winstack1-3 (windows-latest, 4 CPUs): the lint stack on Windows, one change per step.
# Clean lint (+dart_analyze, no format check: no change here touches it) of 300 one-file packages in 15 layers (gen_l1),
# tools from a seeded disk cache (a fresh copy per round), alternating rounds, one output base per arm.
# Arms are cumulative checkouts of main with the prototypes of the lanes' branches:
#   s783 links (#783)   s802 +s1 (#802)   s810 +p0 (#810)   s862 +p0a (#862)   s863 +paths (#863)   s874 +gate (#874)
#   s904 +w904 (#904's analysis half: short project root, sessions off; the summary half adds nothing after #810, S9f)
#   s823 +w823 (#823: unused-summary check from the URIs kept by digest, no re-read)
# #802 is in the stack because #874's gate counts the request's non-summary inputs: with ~490 SDK files each it never fires.
# One run per slice of the stack (a Windows round of all nine arms is ~9 min): STACK below names the slice; neighbours overlap.
set -euo pipefail
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) WIN=1; export MSYS2_ARG_CONV_EXCL="*" ;; *) WIN=0 ;; esac
for v in BASE HEAD AB GITHUB_WORKSPACE RUNNER_TEMP GITHUB_STEP_SUMMARY; do eval "export $v=\"\${$v//\\\\//}\""; done
PY=python3; { command -v python3 > /dev/null && python3 -c 1 2> /dev/null; } || PY=python
export PY
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=1500 SECTION_LIMIT=2100
STACK="${STACK:-s802 s810 s862 s863}"; ROUNDS=5; BUDGET=1100; RUN=winstack2; FMT=1
W="$RUNNER_TEMP/ws"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
T=(--worker_extra_flag=DartAnalyzerSummary=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
patches() {
  case $1 in
    main) echo "" ;; s783) echo "links" ;; s802) echo "links s1" ;; s810) echo "links s1 p0" ;; s862) echo "links s1 p0 p0a" ;;
    s863) echo "links s1 p0 p0a paths" ;; s874) echo "links s1 p0 p0a paths gate" ;;
    s904) echo "links s1 p0 p0a paths gate w904" ;; s823) echo "links s1 p0 p0a paths gate w904 w823" ;;
  esac
}
setup() {
  $PY -m py_compile "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/flow.py" "$HEAD/.optlab/wphases.py"
  local a
  for a in $STACK; do
    if [ "$a" = main ]; then git -C "$BASE" worktree add -q --detach "$GITHUB_WORKSPACE/arm-main" HEAD; else arm "$a" $(patches "$a"); fi
    $PY "$HEAD/.optlab/gen_l1.py" "$W/$a" "$GITHUB_WORKSPACE/arm-$a/rules_dart" --layers 15
    case $a in s904|s823) printf '%s\n' "build --worker_extra_flag=DartAnalyze=--analysis-session-files=0" \
      "build --worker_extra_flag=DartAnalyze=--optlab-short-root=pid" >> "$W/$a/.bazelrc" ;; esac
  done
}
seed() {
  # every arm once, untimed: its tools into one shared disk cache (the tools other than analyzer_summary are the same
  # actions in every arm), then a copy of that cache per arm, which flow.py copies again before each round
  local a t
  for a in $STACK; do
    t=$SECONDS
    (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/shared.cache" "${X[@]}" "${T[@]}" //l0/p0_0 > "$OUT/seed-$a.txt" 2>&1 ||
      { tail -100 "$OUT/seed-$a.txt"; echo "ARM $a DOES NOT BUILD"; B shutdown; exit 0; }
     grep -E '[0-9] process' "$OUT/seed-$a.txt" | tail -1 || true; B clean 2> /dev/null; B shutdown)
    say "seed $a: $((SECONDS - t)) s"
  done
  du -sh "$W/shared.cache" || true
  for a in $STACK; do cp -r "$W/shared.cache" "$W/$a.cache"; done
}
lint() {
  local a args=()
  for a in $STACK; do
    if grep -q "ARM $a DOES NOT BUILD" "$GITHUB_WORKSPACE/optlab-out/sections/seed.log" 2> /dev/null; then say "left out: $a"; continue; fi
    args+=("$a=$W/$a")
  done
  FLAGS="--disk_cache={ws}.run ${T[*]}" WTIME=1 GROUPS_=+dart_analyze BUDGET=$BUDGET COUNT="DartAnalyze DartAnalyzerSummary" \
    $PY "$HEAD/.optlab/flow.py" "$RUN" clean $ROUNDS "${args[@]}"
  for a in $STACK; do
    [ -d "$W/$a/bazel-bin" ] || [ -L "$W/$a/bazel-bin" ] || continue
    (cd "$W/$a"
     ob="$(B info output_base 2> /dev/null | tr -d '\r')"; bb="$(B info bazel-bin 2> /dev/null | tr -d '\r')"
     n="$($PY -c "import json, sys; print(len(json.load(open(sys.argv[1]))[sys.argv[2]]))" "$OUT/$RUN.json" "$a")"
     $PY "$HEAD/.optlab/wphases.py" "$ob" "$RUN $a" "$n"
     cd "$bb"; find . \( -name '*.analyzed' -o -name '*.sum' -o -name '*.unused_inputs' -o -name '*.digest' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"
     cd "$W/$a"; B shutdown) || true
  done
  local first; first="$(echo $STACK | cut -d' ' -f1)"
  for a in $STACK; do
    [ -s "$OUT/outputs-$a.txt" ] || continue
    say "outputs $a: $(wc -l < "$OUT/outputs-$a.txt") files; lines differing from $first: $(diff "$OUT/outputs-$first.txt" "$OUT/outputs-$a.txt" | grep -c '^[<>]' || true)"
  done
}
fmtlaps() {
  # item 3: where a Windows format check request (46 ms against Linux's 11 ms by the execution log) spends its time.
  # main + flaps.patch (format_runner writes its phase times to the worker log), format check only, 3 clean rounds.
  arm fmt flaps
  $PY "$HEAD/.optlab/gen_l1.py" "$W/fmt" "$GITHUB_WORKSPACE/arm-fmt/rules_dart" --layers 15
  (cd "$W/fmt"; last 3 B build --noshow_progress --disk_cache="$W/fmt.cache" --aspects=@rules_dart//dart:analyze.bzl%dart_analyze \
    --output_groups=+dart_format //l0/p0_0; B clean; B shutdown)
  FLAGS="--disk_cache={ws}.run --execution_log_json_file={ws}.exec.json --execution_log_sort=false" GROUPS_=+dart_format \
    COUNT="DartFormat" $PY "$HEAD/.optlab/flow.py" fmtlaps clean 3 fmt="$W/fmt"
  $PY "$HEAD/.optlab/exlog.py" "$W/fmt.exec.json" "fmtlaps, last round" DartFormat
  local ob; ob="$(cd "$W/fmt" && B info output_base 2> /dev/null | tr -d '\r')"
  $PY - "$ob" <<'PY' | tee -a "$GITHUB_STEP_SUMMARY"
import glob, re, statistics as st, sys, collections
ph = collections.defaultdict(list)
for f in glob.glob(sys.argv[1] + "/bazel-workers/*.log"):
    for l in open(f, errors="replace"):
        if "optlab-fmt " not in l: continue
        for k, v in re.findall(r"(\w+)=(\d+)", l): ph[k].append(int(v) / 1000)
n = len(ph["total"]); print(f"### fmtlaps: format_runner phases in the worker, {n} requests (3 rounds), ms")
print("| phase | median | p90 | sum s |\n|---|---|---|---|")
for k, v in ph.items():
    v = sorted(v); print(f"| {k} | {st.median(v):.2f} | {v[int(len(v) * .9)]:.2f} | {sum(v) / 1000:.2f} |")
PY
  (cd "$W/fmt"; B shutdown)
}
smoke setup
section seed seed smoke
section lint lint seed
[ -z "${FMT:-}" ] || section fmtlaps fmtlaps smoke
finish
