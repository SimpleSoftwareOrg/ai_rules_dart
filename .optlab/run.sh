#!/usr/bin/env bash
# L2, sixth agent, runs s9mac / s9win. #904 (short layout root for analyses without a session) was measured on Linux only,
# where the execroot project is ~150 characters and 16 levels deep. macOS (/private/var/tmp/_bazel_<user>/<32 hex>/...) and
# Windows (C:/users/<user>/_bazel_<user>/<8 hex>/...) have other output-base paths. Same workload as s9short's replay: the
# 200 DartAnalyze requests with the most summaries of 300 one-file packages in 15 layers, captured by aquery on this OS,
# replayed to one worker per arm and round, alternating. Tool: main + short.patch (#783 + laps + --optlab-short-root).
# Arms: nosess (sessions off, execroot project, as today), short (sessions off, <system temp>/rda.<pid>), and an
# explicit short directory (macOS: /private/tmp/rda, the resolved /tmp; Windows: D:/r).
# Windows also: lint300 = a clean lint of the same tree with main's rules (item 3), compared with Linux in another run.
set -euo pipefail
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) WIN=1; export MSYS2_ARG_CONV_EXCL="*" ;; *) WIN=0 ;; esac
for v in BASE HEAD AB GITHUB_WORKSPACE RUNNER_TEMP GITHUB_STEP_SUMMARY; do eval "export $v=\"\${$v//\\\\//}\""; done
PY=python3; { command -v python3 > /dev/null && python3 -c 1 2> /dev/null; } || PY=python
export PY
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
export SMOKE_LIMIT=1500 SECTION_LIMIT=1500
W="$RUNNER_TEMP/ws"; R="$RUNNER_TEMP/req.json"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
if [ "$WIN" = 1 ]; then XARM="shortd"; XDIR="D:/r"; else XARM="shortp"; XDIR="/private/tmp/rda"; fi
setup() {
  $PY -m py_compile "$REPLAY" "$HEAD/.optlab/gen_l1.py" "$HEAD/.optlab/flow.py"
  build_tool short short
  ls -la "$TOOLS"; test -s "$TOOLS/short.aot"
  (cd "$BASE/rules_dart" && bazel shutdown)
}
capture() {
  $PY "$HEAD/.optlab/gen_l1.py" "$W/ws" "$BASE/rules_dart" --layers 15
  cd "$W/ws"
  # tools into a disk cache first (lint300 starts every round from a copy of it), then the lint that is captured
  last 3 B build --noshow_progress --disk_cache="$W/ws.cache" "${X[@]}" --output_groups=+dart_format //l0/p0_0
  local t=$SECONDS
  last 3 B build --noshow_progress "${X[@]}" //...
  say "first lint of 300 packages (tools built): $((SECONDS - t)) s"
  B aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -40 "$RUNNER_TEMP/aq.err"; exit 1; }
  B info execution_root 2> /dev/null | tr -d '\r' > "$RUNNER_TEMP/execroot"
  $PY "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$(cat "$RUNNER_TEMP/execroot")" --out="$R" --mnemonics DartAnalyze | tee -a "$GITHUB_STEP_SUMMARY"
  $PY - "$R" <<'PY' | tee -a "$GITHUB_STEP_SUMMARY"
import json, sys
r = json.load(open(sys.argv[1]))[-1]; a = r["args"]; p = a[a.index("--project") + 1] if "--project" in a else "?"
print(f"project of the deepest request: {p} ({len(p)} characters, {p.count('/')} levels below the execroot); env keys {sorted(r['env'])}")
PY
  B shutdown
}
replay() {
  local er; er="$(cat "$RUNNER_TEMP/execroot")"
  say "execroot $er (${#er} characters); system temp: TMPDIR=${TMPDIR:-} TMP=${TMP:-}; explicit arm $XARM=$XDIR"
  $PY "$REPLAY" run --name "short-300-$(uname -s | cut -c1-6)" --requests="$R" --execroot="$er" --flag=--worker-timing --last=200 \
    --rounds=5 --budget=900 --arm nosess="$TOOLS/short.aot" --arm short="$TOOLS/short.aot" --arm "$XARM=$TOOLS/short.aot" \
    --armflag nosess=--analysis-session-files=0 \
    --armflag short=--analysis-session-files=0 --armflag short=--optlab-short-root=pid \
    --armflag "$XARM=--analysis-session-files=0" --armflag "$XARM=--optlab-short-root=$XDIR"
}
lint300() {
  # a clean lint of the replay's tree with main's rules, tools from a fresh copy of the seeded disk cache each round
  FLAGS="--disk_cache={ws}.run --worker_extra_flag=DartAnalyze=--worker-timing --worker_extra_flag=DartAnalyzerSummary=--worker-timing --execution_log_json_file={ws}.exec.json --execution_log_sort=false" \
    WTIME=1 GROUPS_=+dart_analyze,+dart_format BUDGET=700 COUNT="DartAnalyze DartAnalyzerSummary DartFormat DartImportCheck DartKernel DartOutlineStable" \
    $PY "$HEAD/.optlab/flow.py" "lint300-$(uname -s | cut -c1-6)" clean 3 main="$W/ws"
  $PY "$HEAD/.optlab/exlog.py" "$W/ws.exec.json" "lint300-$(uname -s | cut -c1-6), last round" DartAnalyze DartAnalyzerSummary DartFormat
  local ob; ob="$(cd "$W/ws" && B info output_base 2> /dev/null | tr -d '\r')"
  $PY "$HEAD/.optlab/wphases.py" "$ob" "lint300-$(uname -s | cut -c1-6)" 3
  (cd "$W/ws"; B shutdown)
}
smoke setup
section capture capture smoke
section replay replay capture
if [ "$WIN" = 1 ]; then section lint300 lint300 capture; fi
finish
