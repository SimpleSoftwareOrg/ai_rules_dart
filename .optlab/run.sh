#!/usr/bin/env bash
# L5 test-kernel: why is a widget test's pump 5-11 % slower under the rules than under `flutter test` at equal parallelism
# (P5: 244 vs 220 ms at one job)? Flutter 3.47.7, stock_dev_loop + 30 golden tests (gold_ws.py; each times its first
# pumpWidget, matchesGoldenFile and a second pumpWidget), rules = $BASE (main). A shim in place of flutter_tester on both
# sides (tester_shim.sh) keeps each test's kernel, argv and environment, so that (1) the two test kernels are compared
# (kinfo.py: components, libraries, metadata, widget tracking) and the two command lines diffed, and (2) each harness runs
# the OTHER side's kernel of the same test (2x2: harness+environment x kernel), plus stock's FONTCONFIG_FILE under the
# rules and stock without it, plus stock --no-track-widget-creation. All at one job (--local_test_jobs=1 / --concurrency=1),
# round 4: the rules' kernels re-written as one component each (merge.dart) under both harnesses, against both plain sides.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=1100 SMOKE_LIMIT=420
export F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" W="$RUNNER_TEMP/ws" ST="$RUNNER_TEMP/stock" N=30 K="$RUNNER_TEMP/kern"
. "$L/sections.sh"
say() { tee -a "$S"; }
BZ="--nozip_undeclared_test_outputs --test_output=errors --sandbox_writable_path=$RUNNER_TEMP/kern"
now() { date +%s.%N; }
since() { awk "BEGIN{printf \"%.2f\", $(date +%s.%N)-$1}"; }

check() {
  for f in loop_ws gold_ws logs kinfo mkcfg; do python3 -m py_compile "$L/$f.py"; done
  bash -n "$L/tester_shim.sh"
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/gold_ws.py" "$W" "$N"
  mkdir -p "$K"; echo plain > "$K/mode"
  cd "$W"; last 3 bazel build --nobuild //:goldens //:g_000
}
setup() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; echo "Flutter: $((SECONDS - t)) s; $(nproc) CPUs"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; last 3 flutter pub get; last 3 flutter test test/widget_test.dart
}
summ() { # SIDE LABEL WALL RC: medians of the tests of the run just made
  python3 - "$@" "$T" "$W" <<'Q' | say
import glob, json, re, statistics as st, sys
side, label, wall, rc, T, W = sys.argv[1:7]
def med(v): return f"{st.median(v):.0f}" if v else "-"
def iqr(v): return f"{st.quantiles(v, n=4)[0]:.0f}-{st.quantiles(v, n=4)[2]:.0f}" if len(v) > 3 else "-"
p, g, p2, x = [], [], [], []
logs = glob.glob(f"{W}/bazel-testlogs/g_*/test.log") if side == "rules" else [f"{T}/stock-{label}.log"]
for f in logs:
    for m in re.finditer(r"rdf-phase g_\d+ pump=(\d+) golden=(\d+) pump2=(\d+)", open(f, errors="replace").read()):
        p.append(int(m[1]) / 1e3); g.append(int(m[2]) / 1e3); p2.append(int(m[3]) / 1e3)
if side == "rules":
    for f in glob.glob(f"{W}/bazel-testlogs/g_*/test.xml"):
        for tag in re.findall(r"<testcase[^>]*>", open(f).read()):
            a = dict(re.findall(r'(\w+)="([^"]*)"', tag))
            if a.get("name", "").startswith("golden") and "time" in a: x.append(float(a["time"]) * 1e3)
else:
    d = {}
    try:
        for l in open(f"{T}/stock-{label}.json"):
            e = json.loads(l)
            if e.get("type") == "testStart": d[e["test"]["id"]] = [e["time"], e["test"]["name"]]
            if e.get("type") == "testDone" and e["testID"] in d and not e.get("hidden"): d[e["testID"]].append(e["time"])
    except FileNotFoundError: pass
    x = [v[2] - v[0] for v in d.values() if len(v) == 3 and v[1].startswith("golden")]
print(f"| {side} | {label} | {wall} | {rc} | {len(p)} | {med(p)} ({iqr(p)}) | {med(g)} ({iqr(g)}) | {med(p2)} ({iqr(p2)}) | {med(x)} ({iqr(x)}) |")
json.dump({"side": side, "label": label, "wall": wall, "rc": rc, "pump": p, "golden": g, "pump2": p2, "case": x}, open(f"{T}/arm-{side}-{label}.json", "w"))
Q
}
stock_run() { # LABEL MODE [ARGS...]
  local label="$1" t rc=0 w; echo "$2" > "$K/mode"; shift 2; cd "$ST"
  t=$(now); timeout -k 5 300 flutter test --concurrency=1 --reporter expanded --file-reporter "json:$T/stock-$label.json" "$@" test/g > "$T/stock-$label.log" 2>&1 || rc=$?; w=$(since "$t")
  [ "$rc" = 0 ] || { echo "stock $label failed ($rc):"; grep -E "FAIL|Error|error:|Exception" "$T/stock-$label.log" | head -20 || true; tail -30 "$T/stock-$label.log"; cp "$T/stock-$label.log" "$O/"; }
  summ stock "$label" "$w" "$rc"
}
rules_run() { # LABEL MODE [ARGS...]
  local label="$1" t rc=0 w; echo "$2" > "$K/mode"; shift 2; cd "$W"
  t=$(now); bazel test $BZ --nocache_test_results --local_test_jobs=1 --test_timeout=40 "$@" ${TARGETS:-//:goldens} > "$T/rules-$label.log" 2>&1 || rc=$?; w=$(since "$t")
  [ "$rc" = 0 ] || { echo "rules $label failed ($rc):"; tail -40 "$T/rules-$label.log"; cp "$T/rules-$label.log" "$O/"; f=$(ls "$W"/bazel-testlogs/g_*/test.log 2> /dev/null | head -1); [ -z "$f" ] || tail -40 "$f"; }
  summ rules "$label" "$w" "$rc"
}
first() {
  cd "$ST"; last 3 flutter test --update-goldens test/g
  mkdir -p "$W/test/g/goldens"; cp "$ST"/test/g/goldens/*.png "$W/test/g/goldens/"
  cd "$W"; last 3 bazel test $BZ //:goldens
}
install_shim() { # SIDE PATH
  local p="$2"; chmod u+w "$(dirname "$p")" "$p" 2> /dev/null || true
  [ -e "$p.real" ] || mv "$p" "$p.real"
  sed -e "s#@SIDE@#$1#" -e "s#@REAL@#$p.real#" -e "s#@K@#$K#" -e "s#@ST@#$ST#" "$L/tester_shim.sh" > "$p"; chmod +x "$p"
  echo "shim $1: $p ($(sha256sum "$p.real" | cut -c1-16), $(stat -c %s "$p.real") B)"
}
shims() {
  local p rt
  install_shim stock "$F/bin/cache/artifacts/engine/linux-x64/flutter_tester"
  cd "$W"; rt=$(find -L bazel-bin/g_000.runfiles -name flutter_tester 2> /dev/null | head -3 | while read -r p; do readlink -f "$p"; done | sort -u)
  [ -n "$rt" ] || rt=$(find -L "$(bazel info output_base)/external" -maxdepth 9 -name flutter_tester -type f 2> /dev/null | sort -u)
  echo "rules' tester: $rt"; [ -n "$rt" ] || { echo "no flutter_tester of the rules found"; return 1; }
  for p in $rt; do install_shim rules "$p"; done
  echo "#### the two flutter_tester binaries" | say
  sha256sum "$F/bin/cache/artifacts/engine/linux-x64/flutter_tester.real" $(for p in $rt; do echo "$p.real"; done) | sed "s#$T#\$T#; s#^#    #" | say
  echo "| side | run | wall s | rc | tests | pumpWidget ms (IQR) | matchesGoldenFile ms (IQR) | 2nd pumpWidget ms (IQR) | test case ms (IQR) |" | say
  echo "|---|---|---|---|---|---|---|---|---|" | say
  stock_run capture capture; rules_run capture capture
  echo "calls: $(wc -l < "$K/calls.log"); kernels: stock $(ls "$K/stock" | grep -c dill) rules $(ls "$K/rules" | grep -c dill)"
  ls -la "$K/stock" | head -5; ls -la "$K/rules" | head -5
}
kernels() {
  echo "#### the two test kernels of g_000 (kinfo.py)" | say
  python3 "$L/kinfo.py" "$K/rules/g_000_test.dill" "$K/stock/g_000_test.dill" --json "$O/kinfo.json" > "$T/kinfo.txt" || true
  head -2 "$T/kinfo.txt" | say
  python3 - "$O/kinfo.json" <<'Q' | say
import json, sys
from collections import Counter
for r in json.load(open(sys.argv[1])):
    c = r["components"]; libs = sum(x["libraries"] for x in c); md = Counter()
    for x in c:
        for t, n in x["metadata"].items(): md[t] += n
    big = ", ".join("%s B/%d libs" % (format(x["bytes"], ","), x["libraries"]) for x in sorted(c, key=lambda x: -x["bytes"])[:3])
    name = "/".join(r["path"].split("/")[-2:]); tracked = sum(x["tracked"] for x in c)
    mds = ", ".join("%s %d" % (t, n) for t, n in md.items()); darts = sum(1 for x in c for u in x["libs"] if u.startswith("dart:"))
    print(f"| {name} | {r['bytes']:,} | {len(c)} components | {libs} libraries | tracked in {tracked} | largest {big} | {mds} | dart: libs {darts} |")
Q
  sed -n '3,$p' "$T/kinfo.txt" | grep -v "^| " | cut -c1-3000 | say || true
  echo "all kernels: rules $(du -sb "$K/rules" | cut -f1) B in $(ls "$K/rules"/*.dill | wc -l), stock $(du -sb "$K/stock" | cut -f1) B in $(ls "$K/stock"/*.dill | wc -l)" | say
  echo "#### the two command lines of g_000 (paths shortened)" | say
  local s
  for s in stock rules; do
    echo "$s argv:" | say
    sed -n '1,/^---$/p' "$K/$s/g_000_test.cmd" | grep -v '^---$' | sed -e "s#$T#\$T#g" -e 's#/home/runner/.cache/bazel/[^ ]*/execroot#<execroot>#' -e 's#^#    #' | say
  done
  python3 - "$K/stock/g_000_test.cmd" "$K/rules/g_000_test.cmd" "$T" <<'Q' | say
import sys
def env(p):
    s = open(p).read().split("\n---\n", 1)[1]; d = {}
    for l in s.splitlines():
        if "=" in l: k, v = l.split("=", 1); d[k] = v
    return d
a, b, T = env(sys.argv[1]), env(sys.argv[2]), sys.argv[3]
print("environment only under stock:", ", ".join(f"{k}={a[k].replace(T, '$T')[:120]}" for k in sorted(set(a) - set(b))))
print("\nenvironment only under the rules:", ", ".join(f"{k}={b[k].replace(T, '$T')[:120]}" for k in sorted(set(b) - set(a)) if not k.startswith(("TEST_", "BAZEL", "RUNFILES", "JAVA_RUNFILES", "PYTHON_RUNFILES"))))
print("\ndiffering values:", ", ".join(f"{k}: {a[k].replace(T, '$T')[:80]} | {b[k].replace(T, '$T')[:80]}" for k in sorted(set(a) & set(b)) if a[k] != b[k]))
Q
  echo "stock fonts.conf:"; cat "$K/fonts.conf" 2> /dev/null | sed "s#$T#\$T#g" | say || echo "none"
}
probe() { # stock's harness with the rules' kernels on 2 tests first, bounded, with the log (rules' harness with stock's kernels: run 49526328602)
  local rc=0
  mkdir -p "$O/probe"; echo xk > "$K/mode"
  rc=0; cd "$ST"
  timeout -k 5 150 flutter test --concurrency=1 test/g/g_000_test.dart test/g/g_001_test.dart > "$T/probe-stock.log" 2>&1 || rc=$?
  echo "stock's harness with the rules' kernels (2 tests): rc $rc" | say; tail -30 "$T/probe-stock.log"; cp "$T/probe-stock.log" "$O/probe/" || true
  echo plain > "$K/mode"
  [ "$rc" = 0 ] && touch "$T/sxk-ok" || true
}
merge() { # the rules' test kernels re-written as ONE component each (merge.dart over the rules' own package:kernel sources)
  local ob mc
  cd "$W"; ob=$(bazel info output_base 2> /dev/null)
  v=$(cut -d' ' -f1 "$F/bin/cache/dart-sdk/version" | tr . _)
  mc=$(ls -d "$ob"/external/*dart_module_compiler_"$v" 2> /dev/null | head -1 || true)
  [ -n "$mc" ] || mc=$(ls -d "$ob"/external/*dart_module_compiler_* | head -1)
  echo "module compiler sources: $(basename "$mc"); Dart $(cat "$F/bin/cache/dart-sdk/version"); all: $(ls -d "$ob"/external/*dart_module_compiler_* | xargs -n1 basename | tr '\n' ' ')" | say
  python3 "$L/mkcfg.py" "$mc" > "$T/merge_cfg.json"
  mkdir -p "$K/merged" "$T/rules-g"; cp "$K/rules"/g_*_test.dill "$T/rules-g/"
  pd="$F/bin/cache/artifacts/engine/common/flutter_patched_sdk/platform_strong.dill"; [ -e "$pd" ] || pd=$(find "$F/bin/cache/artifacts" -name platform_strong.dill | head -1); echo "platform: ${pd##*/artifacts/}" | say
  "$F/bin/cache/dart-sdk/bin/dart" --packages="$T/merge_cfg.json" "$L/merge.dart" "$T/rules-g" "$K/merged" "$pd" > "$O/merge.txt" 2>&1 || { tail -30 "$O/merge.txt"; return 1; }
  head -3 "$O/merge.txt" | say
  echo "merge: $(grep -c ' ms$' "$O/merge.txt") kernels, $(ls "$K/merged"/*.dill | wc -l) files" | say
  [ "$(ls "$K/merged"/g_*_test.dill | wc -l)" = "$N" ] && touch "$K/merged-ok"
  python3 "$L/kinfo.py" "$K/merged/g_000_test.dill" "$K/rules/g_000_test.dill" --json "$O/kinfo-merged.json" > "$T/kinfo-m.txt" || true
  cut -c1-600 "$T/kinfo-m.txt" | head -5 | say
}
arms() {
  local r a order
  echo "| side | run | wall s | rc | tests | pumpWidget ms (IQR) | matchesGoldenFile ms (IQR) | 2nd pumpWidget ms (IQR) | test case ms (IQR) |" | say
  echo "|---|---|---|---|---|---|---|---|---|" | say
  for r in 1 2 3; do
    case $r in 1|3) order="R0 S0 Sxk Sxm Rxm" ;; 2) order="Rxm Sxm Sxk S0 R0" ;; esac
    for a in $order; do
      case $a in
        R0) rules_run "plain-r$r" plain ;;
        S0) stock_run "plain-r$r" plain ;;
        Sxk) stock_run "rules-kernel-r$r" xk ;;
        Sxm) [ -e "$K/merged-ok" ] && stock_run "rules-kernel-merged-r$r" xm || true ;;
        Rxm) [ -e "$K/merged-ok" ] && rules_run "rules-kernel-merged-r$r" xm || true ;;
      esac
    done
  done
  python3 - "$T" <<'Q' | say
import glob, json, statistics as st, sys
d = {}
for f in glob.glob(sys.argv[1] + "/arm-*.json"):
    j = json.load(open(f)); k = (j["side"], j["label"].rsplit("-r", 1)[0])
    if k[1] == "capture": continue
    for m in ("pump", "golden", "pump2", "case"): d.setdefault(k, {}).setdefault(m, []).extend(j[m])
print("\n| harness | run (all rounds) | n | pumpWidget ms | matchesGoldenFile ms | 2nd pumpWidget ms | test case ms |\n|---|---|---|---|---|---|---|")
for k in sorted(d):
    v = d[k]; md = lambda m: f"{st.median(v[m]):.1f}" if v[m] else "-"
    print(f"| {k[0]} | {k[1]} | {len(v['pump'])} | {md('pump')} | {md('golden')} | {md('pump2')} | {md('case')} |")
Q
}
smoke check
section setup setup
section first first setup
section shims shims first
section kernels kernels shims
section merge merge shims
section arms arms shims
(cd "$W" && bazel shutdown) || true
finish
