#!/usr/bin/env python3
"""Per-mnemonic table of a Bazel JSON execution log (lane L2): spawns, runner, summed and median wall of each spawn.

exlog.py LOG TITLE [MNEMONIC...]
  For each MNEMONIC named, also the median wall per layer bucket of the target (gen_l1 labels //lNN/...), to show
  whether a spawn's cost grows with the depth of its closure. Spawn wall = metrics.totalTime (falls back to
  executionWallTime); worker spawns are timed here too, unlike in a --profile.
"""
import collections, json, os, re, statistics as st, sys

def spawns(path):
    s = open(path).read(); dec = json.JSONDecoder(); i = 0
    while True:
        while i < len(s) and s[i].isspace(): i += 1
        if i >= len(s): return
        o, i = dec.raw_decode(s, i); yield o

def secs(d):
    if isinstance(d, str) and d.endswith("s"): return float(d[:-1])
    if isinstance(d, dict): return float(d.get("seconds", 0)) + d.get("nanos", 0) / 1e9
    return 0.0

log, title = sys.argv[1], sys.argv[2]; deep = sys.argv[3:]
by = collections.defaultdict(list); runners = collections.defaultdict(collections.Counter); layers = collections.defaultdict(lambda: collections.defaultdict(list))
for sp in spawns(log):
    m = sp.get("mnemonic", "?"); mt = sp.get("metrics", {}) or {}
    w = secs(mt.get("totalTime")) or secs(mt.get("executionWallTime"))
    hit = bool(sp.get("cacheHit")) or "cache hit" in sp.get("runner", "")
    runners[m][("hit " if hit else "") + sp.get("runner", "?")] += 1
    if hit: continue
    by[m].append((w, len(sp.get("inputs", []))))
    lab = re.search(r"//l(\d+)/", sp.get("targetLabel", "") or "")
    if lab and m in deep: layers[m][int(lab.group(1)) // 10 * 10].append(w)
rows = [f"### {title}: spawns of the execution log", "", "| mnemonic | ran | runners | wall sum s | median ms | p90 ms | inputs (median) |", "|---|---|---|---|---|---|---|"]
for m, v in sorted(by.items(), key=lambda x: -sum(w for w, _ in x[1])):
    ws = sorted(w for w, _ in v)
    rows.append(f"| {m} | {len(v)} | {', '.join(f'{k} {n}' for k, n in runners[m].most_common())} | {sum(ws):.1f} | {1000 * st.median(ws):.0f} | "
                f"{1000 * ws[int(0.9 * (len(ws) - 1))]:.0f} | {st.median(i for _, i in v):.0f} |")
for m in deep:
    if layers[m]:
        rows += ["", f"{m}: median ms per spawn by layer of the target: " + ", ".join(f"l{k}-{k + 9}: {1000 * st.median(x):.0f} ({len(x)})" for k, x in sorted(layers[m].items()))]
t = "\n".join(rows) + "\n"; print(t)
if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
