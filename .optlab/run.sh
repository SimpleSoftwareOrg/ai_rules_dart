#!/usr/bin/env bash
# G3 declared inputs that no process of an action touches (opened, stat'ed, exec'd, readlink'd), every sandboxed action
# of a clean build: strace -f of the Bazel server, workers off (--spawn_strategy=sandboxed, so each request is its own
# linux-sandbox run), matched to `bazel aquery` by argv (.optlab/audit.py). Workspaces: w20 (20 libraries, package:test
# tests, the five dart_binary modes): build //..., test, lint aspect; f20 (20 Flutter libraries + app): -c dbg and -c opt
# //app:app. Also: which process kinds touch the SDK's snapshots and platform dills (kernel-service, dartdev...).
# And kernel_launcher_test's per-case times (main), for the lead that each launcher case compiles its server from source.
set -euo pipefail
export SECTION_LIMIT=1100 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"
R="$OUT/g3"; mkdir -p "$R"
SB="--spawn_strategy=sandboxed,local --repository_cache=$T/rc --nobuild_runfile_links"
TR="process,chdir,open,openat,stat,lstat,newfstatat,statx,access,faccessat,faccessat2,readlink,readlinkat"

first() {
  which strace || sudo apt-get install -y strace > /dev/null
  strace -V | head -1
  gen "$T/w20" "$HEAD" --libraries=20 --lines=5000 --package-test --binary > "$OUT/logs/gen20.log" 2>&1 || { tail -60 "$OUT/logs/gen20.log"; return 1; }
  gen "$T/f20" "$HEAD" --libraries=20 --lines=5000 --flutter > "$OUT/logs/genf20.log" 2>&1 || { tail -60 "$OUT/logs/genf20.log"; return 1; }
  # fetch only (no trace): the repositories, so the traced build is actions only
  (cd "$T/w20" && bz build --nobuild //... $SB)
  (cd "$T/f20" && bz build --nobuild -c dbg //app:app $SB && bz build --nobuild -c opt //app:app $SB)
}

traced() { # WS NAME then bazel command lines separated by ';'
  local ws=$1 n=$2 cmds=$3 pid spid c
  cd "$ws"
  pid=$(bazel info server_pid 2> /dev/null)
  sudo strace -f --pidns-translation -v -qq -s 4096 -e trace="$TR" -o "$T/$n.trace" -p "$pid" & spid=$!
  sleep 3
  IFS=';' read -r -a parts <<< "$cmds"
  for c in "${parts[@]}"; do
    # shellcheck disable=SC2086
    bz $c $SB --keep_going || echo "($c failed: kept going)"
  done
  sudo kill -INT "$spid" || true; wait "$spid" 2> /dev/null || true
  sudo chmod a+r "$T/$n.trace"; ls -la "$T/$n.trace"
  grep -m 30 'execve(' "$T/$n.trace" | cut -c1-400 > "$R/$n.execve-sample.txt" || true
  grep -c 'execve(' "$T/$n.trace" || true; grep -c 'linux-sandbox' "$T/$n.trace" || true
}

dart20() {
  traced "$T/w20" w20 "build //...;test //tests:all;build //... --aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze"
  bazel aquery 'deps(//...)' --aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze $SB --output=jsonproto > "$T/w20.aq.json" 2> "$OUT/logs/aq20.log" || { tail -50 "$OUT/logs/aq20.log"; return 1; }
  python3 "$HEAD/.optlab/audit.py" "$T/w20.trace" "$T/w20.aq.json" "$R/w20" | tee -a "$SUM"
  zstd -q -T0 -9 "$T/w20.trace" -o "$R/w20.trace.zst"; zstd -q -T0 -9 "$T/w20.aq.json" -o "$R/w20.aq.json.zst"; ls -la "$R"
  bazel shutdown
}
flutter20() {
  traced "$T/f20" f20 "build -c dbg //app:app;build -c opt //app:app"
  bazel aquery -c dbg 'deps(//app:app)' $SB --output=jsonproto > "$T/f20d.aq.json" 2> "$OUT/logs/aqf.log" || { tail -50 "$OUT/logs/aqf.log"; return 1; }
  bazel aquery -c opt 'deps(//app:app)' $SB --output=jsonproto > "$T/f20o.aq.json" 2> "$OUT/logs/aqf.log" || { tail -50 "$OUT/logs/aqf.log"; return 1; }
  python3 "$HEAD/.optlab/audit.py" "$T/f20.trace" "$T/f20d.aq.json,$T/f20o.aq.json" "$R/f20" | tee -a "$SUM"
  zstd -q -T0 -9 "$T/f20.trace" -o "$R/f20.trace.zst"; for x in f20d f20o; do zstd -q -T0 -9 "$T/$x.aq.json" -o "$R/$x.aq.json.zst"; done
  bazel shutdown
}
launcher() {
  cd "$BASE/rules_dart"
  bz test //dart/private/tools:kernel_launcher_test --nocache_test_results --build_tests_only --output_groups=-dart_analyze,-dart_format
  local x; x=$(find -L bazel-testlogs/ -name test.xml -path '*kernel_launcher_test*' 2> /dev/null | head -1 || true)
  [ -n "$x" ] || { echo "no test.xml"; return 1; }
  python3 - "$x" <<'PY' | tee -a "$SUM"
import sys, xml.etree.ElementTree as E
t = E.parse(sys.argv[1]).getroot()
cs = sorted(((float(c.get("time", 0)), c.get("name")) for c in t.iter("testcase")), reverse=True)
print(f"kernel_launcher_test: {len(cs)} cases, {sum(c[0] for c in cs):.2f} s in all; slowest: " + "; ".join(f"{n} {s:.2f} s" for s, n in cs[:8]))
for s in t.iter("testsuite"): print("suite", s.get("name"), s.get("time"))
PY
  tail -60 "$(dirname "$x")/test.log" || true
  grep -o 'Elapsed time: [0-9.]*s\|PASSED in [0-9.]*s' "$LAST" | tail -2 | tee -a "$SUM"
  bazel shutdown
}

smoke first
section dart20 dart20
section flutter20 flutter20
section launcher launcher
finish
