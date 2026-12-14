#!/usr/bin/env python3
"""logs.py TITLE PROFILE.gz [EXEC.json]: per mnemonic, the actions, their summed time and (from a JSON execution log) spawns, inputs, MB."""
import collections, gzip, json, os, sys
title, prof = sys.argv[1:3]; by = collections.defaultdict(list); crit = []
for e in json.load(gzip.open(prof))["traceEvents"]:
    if e.get("ph") != "X": continue
    if e.get("cat") == "action processing": by[e.get("args", {}).get("mnemonic") or e["name"].split()[0]].append(e["dur"] / 1e6)
    if e.get("cat") == "critical path component": crit.append((e["dur"] / 1e6, e["name"]))
sp = collections.defaultdict(list)
if len(sys.argv) > 3:
    dec = json.JSONDecoder(); buf = open(sys.argv[3]).read(); i = 0
    while True:
        while i < len(buf) and buf[i].isspace(): i += 1
        if i >= len(buf): break
        o, i = dec.raw_decode(buf, i)
        sp[o.get("mnemonic", "?")].append((len(o.get("inputs", [])), sum(int(x.get("digest", {}).get("sizeBytes", 0)) for x in o.get("inputs", [])) / 1e6, o.get("runner", "?"), o.get("targetLabel", "")))
out = [f"### {title}", "", "| mnemonic | actions | sum s | mean s | max s | spawns | inputs mean | input MB mean | runner |", "|---|---|---|---|---|---|---|---|---|"]
for m, d in sorted(by.items(), key=lambda x: -sum(x[1]))[:40]:
    s = sp.get(m, []); n = len(s) or 1
    out.append(f"| {m} | {len(d)} | {sum(d):.2f} | {sum(d)/len(d):.3f} | {max(d):.2f} | {len(s)} | {sum(x[0] for x in s)/n:.0f} | {sum(x[1] for x in s)/n:.1f} | {','.join(sorted({x[2] for x in s}))} |")
out += ["", "critical path: " + "; ".join(f"{n} {t:.2f}" for t, n in crit[:14]), ""]
txt = "\n".join(out); print(txt); open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write(txt + "\n")
