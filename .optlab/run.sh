#!/usr/bin/env bash
# L5 goldens: golden-file tests at scale, Flutter 3.47.7, e2e/stock_dev_loop + N golden tests (gold_ws.py), rules ($BASE, main)
# against stock `flutter test` on the same files: update (first run), warm runs, a widget edit that changes no pixel, one golden
# re-encoded (same pixels, other bytes) with the macro's default data and with per-test data, where the time goes (pump, golden
# step, per test), and whether stock's goldens pass under the rules (same rendering).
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
  for f in loop_ws gold_ws logs png_touch; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/gold_ws.py" "$W" "$N"
  cd "$W"; last 3 bazel build --nobuild //:goldens //:g_000
}
setup() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; echo "Flutter: $((SECONDS - t)) s"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; last 3 flutter pub get; last 3 flutter test test/widget_test.dart # tool, tester and caches warm
  flutter test -h | grep -A2 -- "--concurrency" || true
}
stock_run() { # LABEL [ARGS...]: flutter test test/g, wall, per-file json and the printed phases
  local label="$1" t rc=0; shift; cd "$ST"
  t=$(now); flutter test --reporter expanded --file-reporter "json:$T/stock-$label.json" "$@" test/g > "$T/stock-$label.log" 2>&1 || rc=$?
  echo "| stock | $label | $(since "$t") s | rc $rc | $(grep -c "rdf-phase" "$T/stock-$label.log" || true) phases | $(tail -1 "$T/stock-$label.log" | cut -c1-80) |" | say
  [ "$rc" = 0 ] || tail -40 "$T/stock-$label.log"
}
rules_run() { # LABEL [ARGS...]: bazel test //:goldens, wall, tests executed
  local label="$1" t rc=0; shift; cd "$W"
  t=$(now); bazel test $BZ --profile="$O/rules-$label.json.gz" "$@" //:goldens > "$T/rules-$label.log" 2>&1 || rc=$?
  echo "| rules | $label | $(since "$t") s | rc $rc | $(grep -o "Executed [0-9]* out of [0-9]* tests[^.]*" "$T/rules-$label.log" | head -1) | $(grep -c "FAILED" "$T/rules-$label.log" || true) failed lines |" | say
  [ "$rc" = 0 ] || tail -30 "$T/rules-$label.log"
  return 0
}
stock_first() {
  echo "| side | flow | wall | result | detail | |" | say; echo "|---|---|---|---|---|---|" | say
  stock_run update1 --update-goldens
  ls "$ST/test/g/goldens" | wc -l; du -sb "$ST/test/g/goldens"
  mkdir -p "$W/test/g/goldens"; cp "$ST"/test/g/goldens/*.png "$W/test/g/goldens/"
  stock_run warm1
}
rules_first() {
  rules_run first
  python3 "$L/logs.py" "rules: first bazel test //:goldens ($N golden tests), actions by mnemonic" "$O/rules-first.json.gz" | head -30
  local bad; bad=$(grep -c "^FAIL: //:g_" "$T/rules-first.log" || true)
  echo "stock goldens that failed under the rules: $bad of $N" | say
  if grep -q "FAILED" "$T/rules-first.log"; then
    grep -m3 -A12 "Pixel test failed\|non-existent\|failed" "$T/rules-first.log" | head -40 || true
    local f n; for f in $(cd "$W" && ls -d bazel-testlogs/g_*/test.outputs/failures 2> /dev/null); do
      n=$(basename "$(dirname "$(dirname "$f")")"); cp "$W/$f/${n}_testImage.png" "$W/test/g/goldens/$n.png" 2> /dev/null && echo "took the rules' rendering for $n" || true
    done | tail -5
    rules_run first-retake
  fi
  echo "#### fonts: the rules' test bundle against stock's unit_test_assets"
  cd "$W"; local tree; tree=$(find -L bazel-out/ -type d -path "*g_000*flutter_assets" 2> /dev/null | head -1); echo "rules tree: $tree"
  [ -z "$tree" ] || { cat "$tree/FontManifest.json"; echo; find -L "$tree" -type f | sed "s#$tree/##" | sort | head -40; }
  cat "$ST/build/unit_test_assets/FontManifest.json" 2> /dev/null; echo; (cd "$ST/build/unit_test_assets" 2> /dev/null && find . -type f | sort | head -40) || true
}
loops() {
  rules_run warm1 --nocache_test_results; stock_run warm2; rules_run warm2 --nocache_test_results; stock_run warm3
  local r
  for r in 1 2; do
    sed -i "s/const String labCardVersion = '[^']*'/const String labCardVersion = 'e$r'/" "$W/packages/counter_lib/lib/lab_card.dart" "$ST/packages/counter_lib/lib/lab_card.dart"
    if [ $r = 1 ]; then rules_run "edit$r"; stock_run "edit$r"; else stock_run "edit$r"; rules_run "edit$r"; fi
  done
}
golden_change() {
  cd "$W"; local r
  for r in 1 2; do python3 "$L/png_touch.py" "$W/test/g/goldens/g_00$r.png" "a$r"; rules_run "touch-default$r"; done
  sed -i 's/^LAB_PER_TEST = False/LAB_PER_TEST = True/' "$W/BUILD.bazel"; rules_run per-test-first
  for r in 3 4; do python3 "$L/png_touch.py" "$W/test/g/goldens/g_00$r.png" "b$r"; rules_run "touch-pertest$r"; done
}
phases() {
  python3 - "$T" "$W" <<'Q' | say
import glob, json, re, statistics as st, sys
T, W = sys.argv[1:3]
def ph(paths):
    p, g = [], []
    for f in paths:
        for m in re.finditer(r"rdf-phase g_\d+ pump=(\d+) golden=(\d+)", open(f, errors="replace").read()): p.append(int(m[1]) / 1e3); g.append(int(m[2]) / 1e3)
    return p, g
def q(v): return f"{st.median(v):.1f} ms (IQR {st.quantiles(v, n=4)[0]:.1f}-{st.quantiles(v, n=4)[2]:.1f}, n={len(v)})" if len(v) > 3 else str(v)
rp, rg = ph(glob.glob(f"{W}/bazel-testlogs/g_*/test.log")); sp, sg = ph([f"{T}/stock-warm3.log"])
print("| phase | rules (last run) | stock (warm3) |\n|---|---|---|")
print(f"| pumpWidget | {q(rp)} | {q(sp)} |\n| matchesGoldenFile | {q(rg)} | {q(sg)} |")
d = {}
for l in open(f"{T}/stock-warm3.json"):
    e = json.loads(l)
    if e.get("type") == "testStart": d[e["test"]["id"]] = [e["time"], e["test"]["name"]]
    if e.get("type") == "testDone" and e["testID"] in d and not e.get("hidden"): d[e["testID"]].append(e["time"])
s = [v[2] - v[0] for v in d.values() if len(v) == 3 and v[1].startswith("golden")]
x = []
for f in glob.glob(f"{W}/bazel-testlogs/g_*/test.xml"):
    for tag in re.findall(r"<testcase[^>]*>", open(f).read()):
        a = dict(re.findall(r'(\w+)="([^"]*)"', tag))
        if a.get("name", "").startswith("golden") and "time" in a: x.append(float(a["time"]) * 1e3)
print(f"| the test case (start to done) | {q(x)} | {q(s)} |")
Q
}
update_rules() {
  cd "$W"; local i t
  for i in 010 011 012 013 014; do
    t=$(now); bazel run "//:g_$i" -- --update-goldens > "$T/upd-$i.log" 2>&1 || { tail -30 "$T/upd-$i.log"; return 1; }
    echo "| rules | bazel run //:g_$i -- --update-goldens | $(since "$t") s | $(grep -c "wrote golden" "$T/upd-$i.log" || true) written | | |" | say
  done
  stock_run update2 --update-goldens
}
shared() { # one flutter_test_assets tree of the project for all golden tests (flag) instead of one bundle per test (pubspec)
  cd "$W"
  sed -i 's/^LAB_SHARED = False/LAB_SHARED = True/' "$W/BUILD.bazel"
  rules_run shared-first --@rules_flutter//flutter:test_assets=//:gold_assets
  rules_run shared-warm --@rules_flutter//flutter:test_assets=//:gold_assets --nocache_test_results
  python3 - "$O" <<'Q' | say
import glob, gzip, json, sys
print("| profile | FlutterAssets actions | FlutterAssets sum s | TestRunner actions | TestRunner sum s | all actions sum s |\n|---|---|---|---|---|---|")
for f in sorted(glob.glob(sys.argv[1] + "/rules-*.json.gz")):
    d = {}
    for e in json.load(gzip.open(f))["traceEvents"]:
        if e.get("ph") == "X" and e.get("cat") == "action processing":
            m = e.get("args", {}).get("mnemonic") or e["name"].split()[0]; c = d.setdefault(m, [0, 0.0]); c[0] += 1; c[1] += e["dur"] / 1e6
    fa, tr = d.get("FlutterAssets", [0, 0]), d.get("TestRunner", [0, 0])
    print(f"| {f.split('/')[-1][6:-8]} | {fa[0]} | {fa[1]:.1f} | {tr[0]} | {tr[1]:.1f} | {sum(v[1] for v in d.values()):.1f} |")
Q
}
smoke check
section setup setup
section stock_first stock_first setup
section rules_first rules_first stock_first
section loops loops rules_first
section phases phases loops
section golden_change golden_change rules_first
section update update_rules rules_first
section shared shared rules_first
(cd "$W" && bazel shutdown) || true
finish
