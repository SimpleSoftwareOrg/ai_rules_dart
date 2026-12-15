#!/usr/bin/env bash
# session.sh: a user's session on a generated workspace, run INSIDE the cgroup (bazel client, server, workers, tests).
# env: WS (workspace), OB (output base), FLAGS (Bazel command flags), RES (result dir), STEPS (default: build test lint edit)
# Each step's wall time and exit code go to $RES/steps.tsv; a failing step does not stop the next one.
set -uo pipefail
cd "$WS"
mkdir -p "$RES"
: > "$RES/steps.tsv"
B=(bazel --output_base="$OB" --max_idle_secs=600)
read -r -a F <<< "$FLAGS"
step() { # NAME LIMIT bazel-args...
  local n=$1 lim=$2 s e rc; shift 2
  s=$(date +%s.%N)
  timeout "$lim" "${B[@]}" "$@" "${F[@]}" > "$RES/$n.log" 2>&1; rc=$?
  e=$(date +%s.%N)
  awk -v n="$n" -v rc="$rc" -v s="$s" -v e="$e" 'BEGIN{printf "%s\t%s\t%.1f\n", n, rc, e - s}' >> "$RES/steps.tsv"
  [ "$rc" = 0 ] || { echo "step $n exit $rc, last 40 lines:"; tail -40 "$RES/$n.log"; }
  grep -i -E 'evict|killed|out of memory|OOM|worker.*(destroy|died|crash)' "$RES/$n.log" | head -20 > "$RES/$n.events" || true
}
k=0
for s in ${STEPS:-build test lint edit}; do
  case $s in
    build) step build 900 build //... ;;
    test) step test 600 test //tests:all ;;
    lint) step lint 900 build //... --aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze ;;
    edit)
      python3 - <<'PY'
import re, time
p = 'l0/p0_0/lib/x.dart'; s = open(p).read()
s = re.sub(r'(int f\(int x\) \{)( /\*e\d+\*/ print\(\d+\);)?', lambda m: m.group(1) + ' /*e%d*/ print(%d);' % (time.time_ns() % 10**9, time.time_ns() % 10**9), s, count=1)
open(p, 'w').write(s)
PY
      k=$((k + 1)); step "edit$k" 600 test //tests:all ;;
    appdbg) step appdbg 900 build -c dbg //app:app ;;
    appopt) step appopt 900 build -c opt //app:app ;;
  esac
done
# What stays resident after the session: every process of the cgroup, by RSS.
sleep 2
for p in $(cat "$CG/cgroup.procs" 2> /dev/null); do
  r=$(awk '/^VmRSS:/{print int($2/1024)}' "/proc/$p/status" 2> /dev/null) || continue
  a=$(tr '\0' ' ' < "/proc/$p/cmdline" 2> /dev/null | cut -c1-160)
  [ -n "$r" ] && printf '%s\t%s\t%s\n' "$r" "$p" "$a"
done | sort -rn > "$RES/idle.tsv"
"${B[@]}" shutdown > /dev/null 2>&1 || true
exit 0
