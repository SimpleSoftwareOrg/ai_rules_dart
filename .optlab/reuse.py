#!/usr/bin/env python3
"""reuse.py TITLE EXEC.json: of the Flutter kernel actions of external packages, how many came from the disk cache."""
import collections, json, sys
dec = json.JSONDecoder(); buf = open(sys.argv[2]).read(); i = 0; n = collections.Counter(); ran = []
while True:
    while i < len(buf) and buf[i].isspace(): i += 1
    if i >= len(buf): break
    o, i = dec.raw_decode(buf, i)
    out = " ".join(o.get("listedOutputs", []))
    if not o.get("mnemonic", "").startswith(("DartKernel", "DartOutline")) or ".flutter" not in out or "/bin/external/" not in out: continue
    hit = bool(o.get("cacheHit")); n["hit" if hit else "ran"] += 1
    if not hit: ran.append(o.get("targetLabel", "?").split(":")[-1])
print(f"{sys.argv[1]}: {n['hit']} Flutter kernel actions of external packages from the cache, {n['ran']} run again" + (f" ({', '.join(sorted(set(ran))[:8])})" if ran else ""))
if not n: sys.exit("no such action in the log")
