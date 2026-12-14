#!/usr/bin/env python3
"""prof.py TRACE.gz WORKER_LOG_DIR: where the time of a build went: Bazel's trace by category and by mnemonic, and the workers' own phases."""
import collections, glob, gzip, json, re, sys
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]; cat = collections.defaultdict(lambda: [0, 0.0]); mn = collections.defaultdict(lambda: collections.defaultdict(lambda: [0, 0.0]))
for e in ev:
    if e.get("ph") != "X": continue
    c = cat[e.get("cat", "?")]; c[0] += 1; c[1] += e["dur"] / 1e6
    m = e.get("args", {}).get("mnemonic") if isinstance(e.get("args"), dict) else None
    if m: x = mn[m][e["cat"]]; x[0] += 1; x[1] += e["dur"] / 1e6
print("| Bazel trace category | events | summed s |\n|---|---|---|"); [print(f"| {k} | {n} | {s:.1f} |") for k, (n, s) in sorted(cat.items(), key=lambda t: -t[1][1])[:30]]
print("\n| mnemonic | category | events | summed s | ms each |\n|---|---|---|---|---|"); [print(f"| {m} | {k} | {n} | {s:.1f} | {s * 1000 / n:.1f} |") for m, d in mn.items() for k, (n, s) in sorted(d.items(), key=lambda t: -t[1][1])]
lap = collections.defaultdict(lambda: collections.defaultdict(list))
for f in glob.glob(sys.argv[2] + "/*.log"):
    for l in open(f, errors="replace"):
        if " timing " not in l: continue
        tool = re.search(r"-(Dart\w+)\.log", f); t = tool.group(1) if tool else l.split(":")[0]
        for k, v in re.findall(r" (\w+)=(\d+)(?:ms|us)?\b", l): lap[t][k].append(int(v))
for t, d in lap.items():
    print(f"\n| {t} phase | requests | sum | mean | median |\n|---|---|---|---|---|")
    for k, v in sorted(d.items(), key=lambda x: -sum(x[1])): v.sort(); print(f"| {k} | {len(v)} | {sum(v)} | {sum(v) / len(v):.1f} | {v[len(v) // 2]} |")
