#!/usr/bin/env bash
# L5 pump-jobs: is the per-test pump time of golden tests under the rules (291 ms against stock's 177 ms, run 49498855158)
# CPU contention? Flutter 3.47.7, stock_dev_loop + 60 golden tests (gold_ws.py), rules ($BASE, main). Warm runs of all 60 with
# `bazel test --nocache_test_results --local_test_jobs=1|2|4` against stock `flutter test --concurrency=1|2|4`, two rounds in
# rotating order; per run: wall, the median pumpWidget / matchesGoldenFile / test case time of the 60, TestRunner mean.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=420
export F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" W="$RUNNER_TEMP/ws" ST="$RUNNER_TEMP/stock" N=60
. "$L/sections.sh"
say() { tee -a "$S"; }
BZ="--nozip_undeclared_test_outputs --test_output=errors"
now() { date +%s.%N; }
since() { awk "BEGIN{printf \"%.2f\", $(date +%s.%N)-$1}"; }

check() {
  for f in loop_ws gold_ws logs; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/gold_ws.py" "$W" "$N"
  cd "$W"; last 3 bazel build --nobuild //:goldens //:g_000
}
setup() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; echo "Flutter: $((SECONDS - t)) s; $(nproc) CPUs"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; last 3 flutter pub get; last 3 flutter test test/widget_test.dart
  flutter test -h 2>&1 | grep -A3 -- "--concurrency" || true
}
summ() { # SIDE LABEL WALL: medians of the 60 tests of the run just made
  python3 - "$@" "$T" "$W" <<'Q' | say
import glob, json, re, statistics as st, sys
side, label, wall, T, W = sys.argv[1:6]
def med(v): return f"{st.median(v):.0f}" if v else "-"
def iqr(v): return f"{st.quantiles(v, n=4)[0]:.0f}-{st.quantiles(v, n=4)[2]:.0f}" if len(v) > 3 else "-"
p, g, x = [], [], []
logs = glob.glob(f"{W}/bazel-testlogs/g_*/test.log") if side == "rules" else [f"{T}/stock-{label}.log"]
for f in logs:
    for m in re.finditer(r"rdf-phase g_\d+ pump=(\d+) golden=(\d+)", open(f, errors="replace").read()): p.append(int(m[1]) / 1e3); g.append(int(m[2]) / 1e3)
if side == "rules":
    for f in glob.glob(f"{W}/bazel-testlogs/g_*/test.xml"):
        for tag in re.findall(r"<testcase[^>]*>", open(f).read()):
            a = dict(re.findall(r'(\w+)="([^"]*)"', tag))
            if a.get("name", "").startswith("golden") and "time" in a: x.append(float(a["time"]) * 1e3)
else:
    d = {}
    for l in open(f"{T}/stock-{label}.json"):
        e = json.loads(l)
        if e.get("type") == "testStart": d[e["test"]["id"]] = [e["time"], e["test"]["name"]]
        if e.get("type") == "testDone" and e["testID"] in d and not e.get("hidden"): d[e["testID"]].append(e["time"])
    x = [v[2] - v[0] for v in d.values() if len(v) == 3 and v[1].startswith("golden")]
print(f"| {side} | {label} | {wall} | {len(p)} | {med(p)} ({iqr(p)}) | {med(g)} ({iqr(g)}) | {med(x)} ({iqr(x)}) |")
Q
}
stock_run() { # LABEL [ARGS...]
  local label="$1" t rc=0 w; shift; cd "$ST"
  t=$(now); flutter test --reporter expanded --file-reporter "json:$T/stock-$label.json" "$@" test/g > "$T/stock-$label.log" 2>&1 || rc=$?; w=$(since "$t")
  [ "$rc" = 0 ] || { tail -40 "$T/stock-$label.log"; return 1; }
  summ stock "$label" "$w"
}
rules_run() { # LABEL [ARGS...]
  local label="$1" t rc=0 w; shift; cd "$W"
  t=$(now); bazel test $BZ --profile="$O/rules-$label.json.gz" "$@" //:goldens > "$T/rules-$label.log" 2>&1 || rc=$?; w=$(since "$t")
  [ "$rc" = 0 ] || { tail -40 "$T/rules-$label.log"; return 1; }
  summ rules "$label" "$w"
}
first() {
  echo "| side | run | wall s | tests | pumpWidget ms (IQR) | matchesGoldenFile ms (IQR) | test case ms (IQR) |" | say
  echo "|---|---|---|---|---|---|---|" | say
  stock_run update --update-goldens
  mkdir -p "$W/test/g/goldens"; cp "$ST"/test/g/goldens/*.png "$W/test/g/goldens/"
  rules_run first
}
jobs() {
  local r j order
  for r in 1 2; do
    [ $r = 1 ] && order="1 2 4" || order="4 2 1"
    for j in $order; do
      rules_run "j$j-r$r" --nocache_test_results --local_test_jobs=$j
      stock_run "c$j-r$r" --concurrency=$j
    done
  done
  python3 - "$O" <<'Q' | say
import glob, gzip, json, statistics as st, sys
print("\n| rules run | TestRunner actions | mean s | median s | sum s |\n|---|---|---|---|---|")
for f in sorted(glob.glob(sys.argv[1] + "/rules-j*.json.gz")):
    d = [e["dur"] / 1e6 for e in json.load(gzip.open(f))["traceEvents"] if e.get("ph") == "X" and e.get("cat") == "action processing" and (e.get("args", {}).get("mnemonic") == "TestRunner")]
    if d: print(f"| {f.split('/')[-1][6:-8]} | {len(d)} | {st.mean(d):.2f} | {st.median(d):.2f} | {sum(d):.1f} |")
Q
}
smoke check
section setup setup
section first first setup
section jobs jobs first
(cd "$W" && bazel shutdown) || true
finish
