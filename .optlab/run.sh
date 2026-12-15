#!/usr/bin/env bash
# L7 bundle-worker: the release app bundle's last action (RdfBundle: module zip, bundletool, v1 signature) runs in a fresh
# JVM per build today; RdfApk, RdfR8, RdfDex already run in the persistent worker. This branch marks RdfBundle as a worker
# action. One workspace (e2e/android_template, -c opt //:android_release_bundle), A = --strategy=RdfBundle=sandboxed (a new
# JVM per action, as on main), B = the worker. A Dart edit per build (its own string), pairs alternate A B / B A; wall time
# and the RdfBundle action's own time from the profile. Then the same inputs bundled both ways: byte-identical?
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; T="$RUNNER_TEMP"
source "$L/setup.sh"
sudo fallocate -l 6G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1000
W="$HEAD/rules_flutter/e2e/android_template"
PAIRS=8
A=(--strategy=RdfBundle=sandboxed); B=()

check() {
  grep -q 'You have pushed the button this many times:' "$W/lib/main.dart"
  grep -q '"RdfBundle", "Bundling %{label}", worker = True' "$HEAD/rules_flutter/flutter/private/android_model/rules.bzl"
}
first() {
  cd "$W"; local t=$SECONDS
  last 3 bazel build -c opt //:android_release_bundle; echo "first -c opt //:android_release_bundle (fetches): $((SECONDS - t)) s"
  # warm the worker once, as an edit loop would have
  sed -i "s|You have pushed the button[^']*:|You have pushed the button (warm) times:|" lib/main.dart
  last 3 bazel build -c opt //:android_release_bundle
}
build() {  # build <side> <tag>
  local side=$1 tag=$2 t0 t1
  sed -i "s|You have pushed the button[^']*:|You have pushed the button ($tag) times:|" "$W/lib/main.dart"
  t0=$(date +%s.%N)
  if [ "$side" = A ]; then flags=("${A[@]}"); else flags=(); fi
  (cd "$W" && bazel build -c opt "${flags[@]}" --profile="$O/p-$tag.json.gz" //:android_release_bundle > /tmp/b.log 2>&1) || { tail -50 /tmp/b.log; return 1; }
  t1=$(date +%s.%N)
  python3 - "$O/p-$tag.json.gz" "$side" "$tag" "$(python3 -c "print($t1-$t0)")" >> "$O/pairs.txt" <<'P'
import gzip, json, sys
p, side, tag, wall = sys.argv[1:]
ev = json.load(gzip.open(p)); ev = ev["traceEvents"] if isinstance(ev, dict) else ev
b = [e["dur"] / 1e6 for e in ev if e.get("ph") == "X" and str(e.get("name", "")).startswith("Bundling ")]
k = [e["dur"] / 1e6 for e in ev if e.get("ph") == "X" and str(e.get("name", "")).startswith("Compiling Flutter kernel")]
print(side, tag, f"{float(wall):.2f}", f"{max(b) if b else -1:.2f}", f"{max(k) if k else -1:.2f}")
P
  tail -1 "$O/pairs.txt"; grep -E 'processes' /tmp/b.log | tail -1
}
pairs() {
  local i
  : > "$O/pairs.txt"
  for i in $(seq 1 $PAIRS); do
    if [ $((i % 2)) = 1 ]; then build A "e${i}a" || return 1; build B "e${i}b" || return 1
    else build B "e${i}b" || return 1; build A "e${i}a" || return 1; fi
  done
  python3 - "$O/pairs.txt" <<'P'
import sys, statistics as st, math
rows = [l.split() for l in open(sys.argv[1])]
def col(side, c): return [float(r[c]) for r in rows if r[0] == side]
for c, what in ((2, "edit to signed AAB, wall s"), (3, "RdfBundle action s"), (4, "kernel compile s (control)")):
    a, b = col("A", c), col("B", c); n = len(a); w = sum(y < x for x, y in zip(a, b)); e = max(w, n - w)
    p = min(1.0, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n)
    print(f"{what}: A (fresh JVM) median {st.median(a):.2f} ({min(a):.2f}..{max(a):.2f}), B (worker) {st.median(b):.2f} ({min(b):.2f}..{max(b):.2f}); "
          f"B faster in {w}/{n} pairs, sign test p {p:.3f}; median of pair differences {st.median([y - x for x, y in zip(a, b)]):+.2f}")
P
  grep -c . "$O/pairs.txt"
}
same() {
  cd "$W"; local out=bazel-bin/android_release_bundle.aab
  sed -i "s|You have pushed the button[^']*:|You have pushed the button (same) times:|" lib/main.dart
  last 2 bazel build -c opt //:android_release_bundle; cp -L "$out" "$O/b.aab"
  chmod u+w "$(readlink -f "$out")" 2> /dev/null || true; rm -f "$(readlink -f "$out")"
  last 2 bazel build -c opt "${A[@]}" //:android_release_bundle; cp -L "$out" "$O/a.aab"
  ls -l "$O/a.aab" "$O/b.aab"
  if cmp "$O/a.aab" "$O/b.aab"; then echo "SAME BYTES: worker and fresh JVM"; else python3 "$L/zipcmp.py" "worker=$O/b.aab" "fresh=$O/a.aab" | head -40; fi
  # the worker's memory, for the record
  ps -eo rss,args | grep -E 'persistent_worker' | grep -v grep | awk '{s+=$1} END {print "worker JVMs RSS: " s/1024 " MB"}'
  bazel shutdown
}
tests() {
  cd "$HEAD/rules_flutter"; local t=$SECONDS
  last 6 bazel test //flutter/private/android_model/... --test_output=errors; echo "android_model tests: $((SECONDS - t)) s"
  bazel shutdown
}

phases() {
  mkdir -p /tmp/lab-bundle; : > /tmp/lab-bundle/times.txt; local i
  for i in 1 2 3 4 5 6; do build B "ph$i" || return 1; done
  echo "RdfBundle phases in the worker (ms since the request, cumulative):"; cat /tmp/lab-bundle/times.txt
  python3 - /tmp/lab-bundle/times.txt <<'Q'
import sys, statistics as st
rows = [l.split() for l in open(sys.argv[1]) if l.strip()]
rows = [dict(zip(r[0::2], map(int, r[1::2]))) for r in rows][1:]  # the first may still warm classes
prev = None; keys = list(rows[0])
for k in keys:
    d = [r[k] - (r[prev] if prev else 0) for r in rows]; prev = k
    print(f"  {k}: median {st.median(d)} ms ({min(d)}..{max(d)})")
Q
}

smoke check
# round 2: pairs and same bytes done in run 49466529662 (-0.66 s, 8/8, same bytes, 6/6 tests); now the phases inside
section first first
section phases phases first
section tests tests
finish
