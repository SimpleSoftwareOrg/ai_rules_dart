#!/usr/bin/env python3
"""Several variants against one baseline in rounds; the order rotates each round, so drift hits every arm.
abn.py NAME ROUNDS WARMUP arm=CMD arm=CMD ...   (the first arm is the baseline; a failing command aborts)"""
import json, math, os, statistics as st, subprocess, sys, time
name, rounds, warm = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]); arms = [a.split("=", 1) for a in sys.argv[4:]]
def run(c):
    t = time.perf_counter(); r = subprocess.run(["bash", "-euo", "pipefail", "-c", c], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if r.returncode: sys.exit(r.stdout.decode(errors="replace")[-6000:] + f"\nabn: failed: {c}")
    return time.perf_counter() - t
for _ in range(warm):
    for _, c in arms: run(c)
S = {n: [] for n, _ in arms}
for i in range(rounds):
    k = i % len(arms)
    for n, c in arms[k:] + arms[:k]: S[n].append(run(c))
base = S[arms[0][0]]; q = st.quantiles(base, n=4)
out = [f"### {name} ({rounds} rounds, rotating order, {warm} warm-up)", "", f"baseline `{arms[0][0]}`: median {st.median(base):.3f} s, IQR {q[2]-q[0]:.3f} s", "", "| variant | median | difference, median of rounds | change | faster in | sign test p |", "|---|---|---|---|---|---|"]
for n, _ in arms[1:]:
    d = [y - x for x, y in zip(base, S[n])]; w = sum(x < 0 for x in d); m = len(d); e = max(w, m - w)
    p = min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m)
    out.append(f"| {n} | {st.median(S[n]):.3f} s | {st.median(d):+.3f} s | {100*st.median(d)/st.median(base):+.1f}% | {w}/{m} | {p:.3f} |")
t = "\n".join(out) + "\n"; print(t); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
json.dump(S, open(f"{os.environ['GITHUB_WORKSPACE']}/optlab-out/{name}.json", "w"))
