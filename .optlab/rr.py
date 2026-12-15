#!/usr/bin/env python3
"""rr.py NAME ROUNDS WARMUP ARM=[PREP;;;]COMMAND...: every arm once a round, so all servers have the same age at every point.
The order turns by one each round. The first arm is the base; deltas are taken within a round. A failing command ends it."""
import json, math, os, shutil, statistics as st, subprocess, sys, time
BASH = os.environ.get("AB_BASH") or shutil.which("bash") or "bash"  # on Windows, not the WSL bash of System32
name, n, warm = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]); arms = [a.split("=", 1) for a in sys.argv[4:]]; t = {a: [] for a, _ in arms}
for r in range(n + warm):
    k = r % len(arms)
    for a, c in arms[k:] + arms[:k]:
        if ";;;" in c: prep, c = c.split(";;;", 1); subprocess.run([BASH, "-c", prep], check=True) # untimed
        s = time.perf_counter(); p = subprocess.run([BASH, "-c", c], capture_output=True, text=True); d = time.perf_counter() - s
        if p.returncode: print(a, "failed:", p.stdout[-2000:], p.stderr[-4000:]); sys.exit(1)
        if r >= warm: t[a].append(d)
def q(v): v = st.quantiles(v, n=4); return v[2] - v[0]
base = t[arms[0][0]]; out = [f"### {name} ({n} rounds of {len(arms)} arms, {warm} warm-up rounds)", "", "| arm | median | median of deltas | change | IQR | faster in | sign test p | first, last round |", "|---|---|---|---|---|---|---|---|"]
for a, _ in arms:
    v = t[a]; d = [x - y for x, y in zip(v, base)]; f = sum(x < 0 for x in d); m = sum(x != 0 for x in d); p = min(1, 2 * sum(math.comb(m, i) for i in range(min(f, m - f) + 1)) / 2 ** m) if m else 1
    out.append(f"| {a} | {st.median(v):.4f} s | {st.median(d):+.4f} s | {100 * st.median(d) / st.median(base):+.1f} % | {q(v):.4f} s | {f}/{n} | {p:.3f} | {v[0]:.2f}, {v[-1]:.2f} |")
print("\n".join(out)); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write("\n".join(out) + "\n\n"); json.dump(t, open(os.environ["OUT"] + "/rr-" + "".join(c if c.isalnum() else "_" for c in name) + ".json", "w"))
