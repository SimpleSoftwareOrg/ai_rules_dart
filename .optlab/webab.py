#!/usr/bin/env python3
"""webab.py WORKSPACE ROUNDS TARGET...: after each edit, `bazel build -c dbg` of every TARGET, the order rotating per edit.
Edits cycle: app Dart body, library Dart comment, library Dart new public function; then one asset edit at the end.
Prints raw samples as they come; writes a table to $GITHUB_STEP_SUMMARY and optlab-out/webab.json."""
import json, os, re, statistics as st, subprocess, sys, time
ws, rounds, targets = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
os.chdir(ws)
LIB = "packages/counter_lib/lib/counter_lib.dart"
def sub(path, a, b):
    s = open(path).read(); t = re.sub(a, b, s, count=1); assert t != s, (path, a); open(path, "w").write(t)
def add(path, text): open(path, "a").write(text)
EDITS = [
    ("app body", lambda: sub("lib/marks.dart", r"'app\d+'", f"'app{time.time_ns()}'")),
    ("lib comment", lambda: add(LIB, "// edited\n")),
    ("lib API", lambda: add(LIB, f"\n/// New.\nint f{time.time_ns()}() => 1;\n")),
]
def build(t):
    s = time.perf_counter(); r = subprocess.run(["bazel", "build", "-c", "dbg", "//:" + t], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    w = time.perf_counter() - s
    if r.returncode: print(r.stdout[-8000:]); sys.exit(f"build of {t} failed")
    m = re.search(r"(\d+) process(?:es)?", r.stdout)
    return w, int(m[1]) if m else -1
S = {t: [] for t in targets}; rows = []
for t in targets: build(t)  # all up to date first
for i in range(rounds * len(EDITS)):
    name, f = EDITS[i % len(EDITS)]; f()
    order = targets[i % len(targets):] + targets[:i % len(targets)]
    got = {}
    for t in order: got[t] = build(t)
    for t in targets: S[t].append((name, got[t][0], got[t][1]))
    print(f"edit {i} {name}: " + ", ".join(f"{t} {got[t][0]:.2f} s ({got[t][1]} proc)" for t in order), flush=True)
add("assets/a.txt", "edited\n"); asset = {t: build(t) for t in targets}
print("asset: " + ", ".join(f"{t} {asset[t][0]:.2f} s ({asset[t][1]} proc)" for t in targets), flush=True)
def q(v):
    v = sorted(v); n = len(v); return v[n // 4], v[(3 * n) // 4]
base = targets[0]; out = [f"### web debug edit loop: `bazel build -c dbg`, {rounds * len(EDITS)} edits, each built by every target (rotating order)", "",
       "| target | median | IQR | app body | lib comment | lib API | asset | faster than " + base + " in | sign p |", "|---|---|---|---|---|---|---|---|---|"]
from math import comb
for t in targets:
    w = [x[1] for x in S[t]]; lo, hi = q(w)
    per = {k: st.median([x[1] for x in S[t] if x[0] == k]) for k, _ in EDITS}
    if t == base: cmpv, p = "-", "-"
    else:
        wins = sum(1 for a, b in zip(S[base], S[t]) if b[1] < a[1]); n = len(w); k = min(wins, n - wins)
        cmpv = f"{wins}/{n}"; p = f"{min(1.0, 2 * sum(comb(n, j) for j in range(k + 1)) / 2 ** n):.4f}"
    out.append(f"| {t} | {st.median(w):.2f} s | {lo:.2f}-{hi:.2f} | {per['app body']:.2f} | {per['lib comment']:.2f} | {per['lib API']:.2f} | {asset[t][0]:.2f} | {cmpv} | {p} |")
print("\n".join(out))
open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write("\n".join(out) + "\n\n")
os.makedirs(os.environ["GITHUB_WORKSPACE"] + "/optlab-out", exist_ok=True)
json.dump({"samples": S, "asset": asset}, open(os.environ["GITHUB_WORKSPACE"] + "/optlab-out/webab.json", "w"))
