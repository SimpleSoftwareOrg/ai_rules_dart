#!/usr/bin/env bash
# L7 integ-android: #852's one-program idea on Android. e2e/integration_android (main's rules, debug Android integration test
# on the rules' hermetic x86_64 emulator), N copies of its app_test.dart as integration_test/lab_<i>_test.dart.
# A: N targets as today (one file each: its own kernel, APK, emulator boot). B: one target over the same files, main =
# a generated all<N>_test.dart that imports each file with a prefix and runs its main in a group (no rule change).
# Every `bazel test` follows an edit of lib/main.dart (MaterialApp title), A and B alternate (ABBA order per pair).
# Both sides: --worker_quit_after_build, as the workspace's e2e.yaml does on 16 GB runners (worker JVMs + emulators).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
sudo chmod 666 /dev/kvm
SECTION_LIMIT=1750
W="$HEAD/rules_flutter/e2e/integration_android"
N=${LAB_N:-10}; PAIRS=${LAB_PAIRS:-3}
ROWS="$O/rows.jsonl"; : > "$ROWS"
TA=$(for i in $(seq 0 $((N - 1))); do printf '//:lab_%d ' "$i"; done); TB="//:lab_all$N"
FLAGS="--worker_quit_after_build --test_output=errors --nocache_test_results"
now() { date +%s.%N; }

check() {
  cd "$W"
  grep -q "title: 'Integration Android Counter'" lib/main.dart
  python3 - "$N" <<'P'
import re, sys
n = int(sys.argv[1]); b = open("BUILD.bazel").read()
m = re.search(r"flutter_integration_test\(\n    name = \"app_test\",\n(.*?)\n\)\n", b, re.S)
assert m, "no app_test target"
body = m.group(1)
assert 'srcs = ["integration_test/app_test.dart"],' in body
src = open("integration_test/app_test.dart").read()
for i in range(n):
    open(f"integration_test/lab_{i}_test.dart", "w").write(src)
imports = "".join(f"import 'lab_{i}_test.dart' as lab_{i};\n" for i in range(n))
groups = "".join(f"  group('lab_{i}', lab_{i}.main);\n" for i in range(n))
open(f"integration_test/all{n}_test.dart", "w").write(
    "// Lab: the test files of this directory as one program.\nimport 'package:flutter_test/flutter_test.dart';\n\n" + imports + "\nvoid main() {\n" + groups + "}\n")
out = ["\n# Lab: N copies of app_test.dart, each its own target (A), and all of them as one program (B)."]
for i in range(n):
    out.append("flutter_integration_test(\n    name = \"lab_%d\",\n%s\n)\n" % (i, body.replace("integration_test/app_test.dart", f"integration_test/lab_{i}_test.dart")))
files = ", ".join(f'"integration_test/lab_{i}_test.dart"' for i in range(n))
out.append("flutter_integration_test(\n    name = \"lab_all%d\",\n%s\n    main = \"integration_test/all%d_test.dart\",\n)\n" % (
    n, body.replace('srcs = ["integration_test/app_test.dart"],', f'srcs = ["integration_test/all{n}_test.dart", {files}],'), n))
open("BUILD.bazel", "a").write("\n".join(out))
P
  tail -30 BUILD.bazel; cat "integration_test/all${N}_test.dart"
}

edit() { sed -i "s|title: 'Integration Android Counter[^']*'|title: 'Integration Android Counter $1'|" "$W/lib/main.dart"; }
bt() { # bt SIDE TAG TARGETS...: edit-free bazel test with a profile; one JSON row; never fails the section
  local side=$1 tag=$2 t rc=0; shift 2; t=$(now)
  (cd "$W" && bazel test $FLAGS --profile="$O/p-$tag.json.gz" "$@") > "$O/t-$tag.log" 2>&1 || rc=$?
  local w; w=$(python3 -c "print(f'{$(now) - $t:.2f}')")
  [ "$rc" = 0 ] || { tail -60 "$O/t-$tag.log"; echo "FAILED $tag ($rc)"; }
  local boots="" x; for x in "$@"; do boots="$boots$(grep -o "booted in [0-9]* s" "$W/bazel-testlogs/${x#//:}/test.log" 2> /dev/null | awk '{print $3}' | tr '\n' ' ')"; done
  python3 - "$O/p-$tag.json.gz" "$side" "$tag" "$w" "$rc" "$boots" <<'Q' | tee -a "$ROWS"
import gzip, json, sys
prof, side, tag, wall, rc, boots = sys.argv[1:]
ev = json.load(gzip.open(prof))["traceEvents"]
m = {}
for e in ev:
    a = e.get("args") or {}
    if e.get("ph") == "X" and e.get("cat") == "action processing" and a.get("mnemonic"):
        m[a["mnemonic"]] = m.get(a["mnemonic"], 0) + e.get("dur", 0) / 1e6
build = sum(v for k, v in m.items() if k != "TestRunner")
top = sorted(m.items(), key=lambda x: -x[1])[:6]
print(json.dumps({"tag": tag, "side": side, "wall": float(wall), "rc": int(rc), "boots": boots, "test_s": round(m.get("TestRunner", 0), 2),
                  "build_actions_s": round(build, 2), "top": [f"{k}:{v:.1f}" for k, v in top]}))
Q
  free -m | awk 'NR==2{print "  mem used " $3 " MB"} NR==3{print "  swap used " $3 " MB"}'
}

build() {
  cd "$W"
  local t=$SECONDS
  last 3 bazel build --worker_quit_after_build $TA $TB
  echo "clean build of $N + 1 test apps: $((SECONDS - t)) s"
  bazel info output_base 2> /dev/null | tail -1
}

passes() { # what B's one program ran: tests passed per group
  cd "$W"; grep -c "PASS" "bazel-testlogs/lab_all$N/test.log" || true; grep -E "passed|failed" "bazel-testlogs/lab_all$N/test.log" | tail -3
}

ab() {
  local i s
  for i in $(seq 1 "$PAIRS"); do
    for s in $(if [ $((i % 2)) = 1 ]; then echo A B; else echo B A; fi); do
      edit "p$i$s"
      if [ "$s" = A ]; then bt A "n$N-$i-A" $TA; else bt B "n$N-$i-B" $TB; fi
    done
  done
  python3 - "$ROWS" <<'Q' | tee -a "$GITHUB_STEP_SUMMARY"
import json, math, statistics as st, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip() and not json.loads(l)["tag"].startswith("warm")]
pairs = {}
for r in rows: pairs.setdefault(r["tag"].rsplit("-", 1)[0], {})[r["side"]] = r
ps = [p for p in pairs.values() if "A" in p and "B" in p]
for f in ("wall", "test_s", "build_actions_s"):
    a = [p["A"][f] for p in ps]; b = [p["B"][f] for p in ps]; d = [y - x for x, y in zip(a, b)]; k = sum(x < 0 for x in d); n = len(d)
    pv = min(1.0, 2 * sum(math.comb(n, j) for j in range(0, min(k, n - k) + 1)) / 2 ** n) if n else 1
    print(f"| {f} | {n} pairs | A {st.median(a):.1f} ({min(a):.1f}..{max(a):.1f}) | B {st.median(b):.1f} ({min(b):.1f}..{max(b):.1f}) | B-A {st.median(d):+.1f} | B faster {k}/{n} | p {pv:.3f} |")
print("failed runs:", [r["tag"] for r in rows if r["rc"] != 0])
Q
}

smoke check
section build build
section ab ab build
section passes passes build
finish
