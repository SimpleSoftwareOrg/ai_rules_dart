#!/usr/bin/env bash
# E3: where the CPU goes inside the module compiler and the kernel linker (perf over the AOT snapshots), warm phases, worker memory.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
(sudo apt-get update -qq && sudo apt-get install -y -qq linux-tools-common "linux-tools-$(uname -r)") >/dev/null 2>&1 || echo "perf install failed"
sudo sysctl -qw kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0; perf --version
gen "$T/g" "$HEAD" --libraries=600 --lines=150000 --package-test --binary
cd "$T/g"; OB=$(bazel info output_base 2>/dev/null); D=--@rules_dart//dart:extra_dart_defines
bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -2
bazel build //tests:all "${timing_flags[@]}" $D=N=0 2>&1 | tail -2
ps -eo pid,rss,etimes,args | grep -i "dartaotruntime" | grep -v grep | cut -c1-200 || true
P() { # name, pid list, command...
  local n=$1 pids=$2; shift 2
  perf record -q -F 499 -g -p "$pids" -o "$T/$n.data" & local w=$!; sleep 1; "$@" 2>&1 | tail -2; kill -INT $w; wait $w || true
  perf report -i "$T/$n.data" --no-children -g none --percent-limit 0.4 --stdio -F overhead,dso,symbol 2>/dev/null | grep -v '^#' | grep -v '^$' | cut -c1-170 | head -70 > "$OUT/$n.self.txt" || true
  perf report -i "$T/$n.data" --children -g none --percent-limit 1.5 --stdio -F overhead_children,overhead,symbol 2>/dev/null | grep -v '^#' | grep -v '^$' | cut -c1-170 | head -110 > "$OUT/$n.incl.txt" || true
  echo "=== $n self"; cat "$OUT/$n.self.txt"; echo "=== $n incl"; cat "$OUT/$n.incl.txt"
}
pids() { pgrep -f "$1" | paste -sd, -; }
for f in "$OB"/bazel-workers/*.log; do wc -c "$f"; done
snap() { for f in "$OB"/bazel-workers/*.log; do echo "$f $(wc -c < "$f")"; done > "$T/off"; }
since() { mkdir -p "$T/fake/bazel-workers"; rm -f "$T/fake/bazel-workers/"*; while read -r f n; do tail -c +$((n+1)) "$f" > "$T/fake/bazel-workers/$(basename "$f")"; done < "$T/off"; phases "$T/fake"; }
snap; bazel build //tests:all "${timing_flags[@]}" $D=N=1 2>&1 | tail -2; { echo '### warm rebuild of every module'; echo '```'; since; echo '```'; } | tee -a "$SUM"
ps -eo pid,rss,args | grep -i "dartaotruntime" | grep -v grep | cut -c1-160 || true
P modules "$(pids module_compiler)" bazel build //tests:all "${timing_flags[@]}" $D=N=2
ps -eo pid,rss,args | grep -i "dartaotruntime" | grep -v grep | cut -c1-160 || true
edits() { for i in 1 2 3 4 5 6 7 8 9 10 11 12; do python3 - "$i" <<'PY'
import re,sys
p="l0/p0_0/lib/x.dart"; s=open(p).read(); s=re.sub(r"(int f\(int x\) \{)( /\*e\*/ print\(\d+\);)?",lambda m:m.group(1)+" /*e*/ print(%s);"%sys.argv[1],s,count=1); open(p,"w").write(s)
PY
bazel build //tests:all "${timing_flags[@]}" $D=N=2 2>&1 | grep Elapsed; done; }
snap; edits; { echo '### 12 leaf body edits, 20 tests linked after each'; echo '```'; since; echo '```'; } | tee -a "$SUM"
sed -i 's/print(1[0-9]*);/print(99);/' l0/p0_0/lib/x.dart
P links "$(pids kernel_link)" edits
snap; for i in 1 2 3 4 5 6; do echo "int api$i([int a = 1]) => a;" >> l0/p0_0/lib/x.dart; bazel build //tests:all "${timing_flags[@]}" $D=N=2 2>&1 | grep Elapsed; done; { echo '### 6 leaf API edits'; echo '```'; since; echo '```'; } | tee -a "$SUM"
# one test, traced
mkdir -p "$OUT/w"; cp "$OB"/bazel-workers/*.log "$OUT/w/"
bazel run --script_path="$T/t0.sh" //tests:t0_test $D=N=2 2>&1 | tail -1; strace -f -tt -T -e trace=execve,fsync,fdatasync,openat,exit_group -o "$OUT/t0.strace" bash "$T/t0.sh" >/dev/null 2>&1 || true
grep -c . "$OUT/t0.strace"; grep -E "execve|fsync|exit_group" "$OUT/t0.strace" | cut -c1-200 | head -40
perf record -q -F 1999 -g -o "$T/t0.data" bash "$T/t0.sh" >/dev/null 2>&1 || true
perf report -i "$T/t0.data" --no-children -g none --percent-limit 1 --stdio -F overhead,comm,dso,symbol 2>/dev/null | grep -v '^#' | grep -v '^$' | cut -c1-150 | head -50
