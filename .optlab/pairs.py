#!/usr/bin/env python3
"""Paired spawn times of one mnemonic in two arms' JSON execution logs, matched by target (lane L2).

pairs.py TITLE MNEMONIC A_LOG B_LOG [A_LOG B_LOG ...]: every target that ran the mnemonic in both logs of a pair is one pair
(several log pairs = several rounds). Prints sums, medians, median of the differences, how often B was faster, and the sign
test p (exact up to 60 pairs, normal approximation above); also by layer bucket of gen_l1 labels."""
import collections, json, math, os, re, statistics as st, sys

def spawns(path):
    s = open(path).read(); dec = json.JSONDecoder(); i = 0
    while True:
        while i < len(s) and s[i].isspace(): i += 1
        if i >= len(s): return
        o, i = dec.raw_decode(s, i); yield o

def secs(d): return float(d[:-1]) if isinstance(d, str) and d.endswith("s") else 0.0

def times(path, mn):
    r = {}
    for sp in spawns(path):
        if sp.get("mnemonic") != mn or sp.get("cacheHit") or "cache hit" in sp.get("runner", ""): continue
        mt = sp.get("metrics") or {}
        r[(sp.get("targetLabel") or "?") + "|" + (sp.get("listedOutputs") or ["?"])[0]] = secs(mt.get("totalTime")) or secs(mt.get("executionWallTime"))
    return r

def sign_p(d):
    nz = [x for x in d if x]; k = len(nz); w = sum(x < 0 for x in nz)
    if not k: return 1.0
    if k <= 60:
        e = max(w, k - w); return min(1.0, 2 * sum(math.comb(k, j) for j in range(e, k + 1)) / 2 ** k)
    z = (abs(w - k / 2) - 0.5) / math.sqrt(k / 4); return math.erfc(z / math.sqrt(2))

title, mn = sys.argv[1], sys.argv[2]; logs = sys.argv[3:]
P = []; by = collections.defaultdict(list)
for a, b in zip(logs[::2], logs[1::2]):
    ta, tb = times(a, mn), times(b, mn)
    for k in sorted(set(ta) & set(tb)):
        P.append((ta[k], tb[k])); m = re.search(r"//l(\d+)/", k)
        if m: by[int(m.group(1)) // 10 * 10].append((ta[k], tb[k]))
if not P: sys.exit(f"{title}: no {mn} spawn in both arms")
d = [y - x for x, y in P]
rows = [f"### {title}: {mn}, {len(P)} spawns paired by target over {len(logs) // 2} round(s)", "",
        "| | A sum s | B sum s | A median ms | B median ms | median of B - A ms | B faster in | sign test p |", "|---|---|---|---|---|---|---|---|"]
def row(name, pp):
    dd = [y - x for x, y in pp]
    return (f"| {name} | {sum(x for x, _ in pp):.2f} | {sum(y for _, y in pp):.2f} | {1000 * st.median(x for x, _ in pp):.1f} | "
            f"{1000 * st.median(y for _, y in pp):.1f} | {1000 * st.median(dd):+.1f} | {sum(x < 0 for x in dd)}/{len(dd)} | {sign_p(dd):.3g} |")
rows.append(row("all", P))
for k in sorted(by): rows.append(row(f"l{k}-{k + 9}", by[k]))
t = "\n".join(rows) + "\n"; print(t)
if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
