#!/usr/bin/env python3
"""multi.py NAME ROUNDS SPEC...: rotating timing of several variants; SPEC is "label|prep command|timed command" (prep may be empty).
Each round runs every variant once, the order rotating by one per round, so drift hits all. Prints raw samples as they come;
a table of medians and IQRs, and of each variant against the one before it and against the first (B faster in, sign-test p),
goes to stdout, $GITHUB_STEP_SUMMARY and optlab-out/NAME.json. A failing command aborts: a broken run is never a data point."""
import json, os, statistics as st, subprocess, sys, time
from math import comb
name, rounds, specs = sys.argv[1], int(sys.argv[2]), [s.split("|", 2) for s in sys.argv[3:]]
def sh(c, what):
    r = subprocess.run(["bash", "-euo", "pipefail", "-c", c], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if r.returncode: sys.stdout.write(r.stdout.decode(errors="replace")[-8000:]); sys.exit(f"multi: {what} failed with {r.returncode}: {c}")
S = {s[0]: [] for s in specs}
for i in range(rounds):
    order = specs[i % len(specs):] + specs[:i % len(specs)]
    for label, prep, cmd in order:
        if prep.strip(): sh(prep, "prep of " + label)
        t = time.perf_counter(); sh(cmd, label); w = time.perf_counter() - t; S[label].append(w)
        print(f"{name} round {i} {label}: {w:.2f} s", flush=True)
def iqr(v): v = sorted(v); n = len(v); return f"{v[n // 4]:.2f}-{v[(3 * n) // 4]:.2f}"
def sign(a, b):
    wins = sum(1 for x, y in zip(a, b) if y < x); n = len(a); k = min(wins, n - wins)
    return f"{wins}/{n}", min(1.0, 2 * sum(comb(n, j) for j in range(k + 1)) / 2 ** n)
labels = [s[0] for s in specs]; first = labels[0]
out = [f"### {name} ({rounds} rounds, order rotating)", "", "| variant | median | IQR | against the row above: faster in, p, change | against " + first + ": faster in, p, change |", "|---|---|---|---|---|"]
for k, l in enumerate(labels):
    m = st.median(S[l]); cells = []
    for ref in ((labels[k - 1] if k else None), (first if k else None)):
        if ref is None: cells.append("-"); continue
        w, p = sign(S[ref], S[l]); d = st.median([y - x for x, y in zip(S[ref], S[l])])
        cells.append(f"{w}, p {p:.3f}, {d:+.2f} s ({100 * d / st.median(S[ref]):+.0f} %)")
    out.append(f"| {l} | {m:.2f} s | {iqr(S[l])} | {cells[0]} | {cells[1]} |")
print("\n".join(out), flush=True)
open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write("\n".join(out) + "\n\n")
os.makedirs(os.environ.get("GITHUB_WORKSPACE", ".") + "/optlab-out", exist_ok=True)
json.dump(S, open(os.environ.get("GITHUB_WORKSPACE", ".") + f"/optlab-out/{name}.json", "w"))
