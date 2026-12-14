#!/usr/bin/env bash
# Where the time of a first build of 1,000 small modules goes, with all patches of this lane applied: Bazel, spawns, worker phases, CPU by function.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=300 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
T="--worker_extra_flag=DartKernel=--worker-timing --worker_extra_flag=DartKernelLink=--worker-timing"
one() { # WS NAME FLAGS...: a build with empty outputs but fetched repositories and a warm server
  local w=$1 n=$2; shift 2; cd "$WS/$w"; last 1 $BZ build "$@" //bin:kernel; $BZ clean; rm -rf "$($BZ info output_base)"/bazel-workers/*.log
  cpu "$n" "cd $WS/$w && $BZ build $T $* --profile=$OUT/$n.gz --slim_profile=false --experimental_profile_include_target_label //bin:kernel"
  python3 "$LAB/prof.py" "$OUT/$n.gz" "$($BZ info output_base)/bazel-workers" | tee "$OUT/$n.md" | tee -a "$GITHUB_STEP_SUMMARY"; }
tiny() { ws s "$HEAD" --layers 3 --files 3 --bin; one s tiny; cd "$WS/s"; $BZ shutdown; which perf || ls /usr/lib/linux-tools*/*/perf || true; }
big() { ws k "$HEAD" --layers 50 --files 3 --bin; one k cold-1000; }
main() { ws m "$BASE" --layers 50 --files 3 --bin; one m cold-1000-main; cd "$WS/m"; $BZ shutdown; }
cpuprof() { # CPU samples of the server and of the workers during one more such build
  cd "$WS/k"; local P; P=$(ls /usr/lib/linux-tools*/*/perf /usr/bin/perf 2>/dev/null | head -1); [ -n "$P" ] || { sudo apt-get install -y linux-tools-generic > /dev/null 2>&1; P=$(ls /usr/lib/linux-tools*/*/perf | head -1); }
  $BZ clean; sudo sysctl -q kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0; sudo "$P" record -a -g -F 199 -o "$RUNNER_TEMP/perf.data" -- sleep 600 & sleep 2
  $BZ build //bin:kernel > /dev/null 2>&1; sudo pkill -INT -f "perf record" || true; sleep 3; sudo chown "$USER" "$RUNNER_TEMP/perf.data"
  "$P" report -i "$RUNNER_TEMP/perf.data" --no-children --sort comm --stdio -g none 2>/dev/null | grep -v "^#" | head -25
  "$P" report -i "$RUNNER_TEMP/perf.data" --no-children --sort comm,dso,symbol --stdio -g none 2>/dev/null | grep -v "^#" | head -90 | tee "$OUT/perf-symbols.txt"; }
jfr() { # the server's own CPU by method: a Java profile through Bazel's --starlark_cpu_profile shows only Starlark, so use jcmd's thread dump sampling
  cd "$WS/k"; $BZ clean; local pid; pid=$($BZ info server_pid); ( for i in $(seq 1 60); do sudo -u "$USER" "$($BZ info java-home 2>/dev/null)/bin/jcmd" "$pid" Thread.print 2>/dev/null || break; sleep 0.3; done > "$OUT/threads.txt" ) & sleep 0.5; $BZ build //bin:kernel > /dev/null 2>&1; wait || true
  grep -A3 'RUNNABLE' "$OUT/threads.txt" | grep "at " | sort | uniq -c | sort -rn | head -40; }
starlark() { # what is left of the analysis: Starlark by function, and Bazel's own phases
  ws an "$HEAD" --layers 150; ws at "$HEAD" --layers 50 --tests 400; local n; for n in an at; do (cd "$WS/$n"; $BZ build --nobuild //... > /dev/null 2>&1; $BZ build --nobuild --define=w=1 //... > /dev/null 2>&1); prof $n //... 45
    python3 "$LAB/prof.py" "$OUT/$n.trace.gz" /nonexistent | head -40; (cd "$WS/$n"; $BZ dump --rules 2>/dev/null | head -25; $BZ shutdown); done; }
smoke tiny
section big big
section main main
section cpuprof cpuprof big
section threads jfr big
section starlark starlark
finish
