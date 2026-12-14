#!/usr/bin/env python3
"""count.py TITLE EXEC.json: the spawns a build ran, per mnemonic (a hit in the local action cache leaves no spawn), and their summed seconds."""
import collections, json, sys
dec = json.JSONDecoder(); buf = open(sys.argv[2]).read(); i = 0; n = collections.Counter(); t = collections.Counter(); ext = 0
while True:
    while i < len(buf) and buf[i].isspace(): i += 1
    if i >= len(buf): break
    o, i = dec.raw_decode(buf, i); m = o.get("mnemonic", "?"); n[m] += 1
    t[m] += float(str((o.get("metrics") or {}).get("executionWallTime", "0s")).rstrip("s") or 0)
    if m.startswith("DartKernel") and "/bin/external/" in " ".join(o.get("listedOutputs", [])): ext += 1
print(f"{sys.argv[1]}: {sum(n.values())} spawns, {ext} of them kernel actions of external packages; " + ", ".join(f"{m} {c} ({t[m]:.1f} s)" for m, c in n.most_common(14)))
