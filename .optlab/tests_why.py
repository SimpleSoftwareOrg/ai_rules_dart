#!/usr/bin/env python3
"""tests_why.py TITLE BEFORE.json AFTER.json: for each test that ran in AFTER (a JSON execution log), which of its inputs differ
from the same test's run in BEFORE, grouped by kind of file; and how many ran with all inputs equal."""
import collections, json, os, re, sys
K = {}
def runs(path):
    dec = json.JSONDecoder(); buf = open(path).read(); i = 0; r = {}
    while True:
        while i < len(buf) and buf[i].isspace(): i += 1
        if i >= len(buf): break
        o, i = dec.raw_decode(buf, i)
        m = o.get("mnemonic", "")
        if m == "TestRunner": r[o.get("targetLabel", "?")] = {x["path"]: x.get("digest", {}).get("hash") for x in o.get("inputs", [])}
        elif m.startswith(("DartKernel", "DartOutline", "FlutterKernel", "DartLink", "FlutterTestKernel")) or "Kernel" in m:
            K[(m, tuple(o.get("listedOutputs", [])))] = tuple(sorted((x["path"], x.get("digest", {}).get("hash")) for x in o.get("actualOutputs", [])))
    return r
def kind(p):
    b = os.path.basename(p)
    if b.endswith("_test.dill"): return "the test's own kernel"
    if b.endswith("flutter_base.dill"): return "the framework base kernel"
    if b.endswith((".dill", ".kmod")) or ".kmod/" in p: return "another kernel"
    return "other: " + b
title, a, b = sys.argv[1:4]; A = runs(a); KA = dict(K); K.clear(); B = runs(b); KB = dict(K)
same = 0; why = collections.Counter(); first = []
for t, inp in B.items():
    old = A.get(t)
    if old is None: why["not in the earlier log"] += 1; continue
    diff = sorted(p for p in set(inp) | set(old) if inp.get(p) != old.get(p))
    if not diff: same += 1; continue
    why[" + ".join(sorted({kind(p) for p in diff}))] += 1
    if len(first) < 3: first.append(f"{t}: {', '.join(os.path.basename(p) for p in diff[:6])}")
print(f"{title}: {len(B)} tests ran; {same} of them with every input equal to their earlier run; changed inputs: " + "; ".join(f"{k} {v}" for k, v in why.most_common()))
for f in first: print("  e.g. " + f)
kc = collections.Counter()
for k, v in KB.items(): kc[(k[0], "not in the earlier log" if k not in KA else ("same bytes" if KA[k] == v else "different bytes"))] += 1
print("  kernel spawns of the later build: " + "; ".join(f"{m} {w} {n}" for (m, w), n in sorted(kc.items())))
