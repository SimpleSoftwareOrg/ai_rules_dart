#!/usr/bin/env python3
"""count.py TITLE EXEC.json: the spawns a build ran, per mnemonic (a hit in the local action cache leaves no spawn), split into
executed and disk-cache hits, and their summed seconds."""
import collections, json, sys
dec = json.JSONDecoder(); buf = open(sys.argv[2]).read(); i = 0; n = collections.Counter(); h = collections.Counter(); t = collections.Counter()
while True:
    while i < len(buf) and buf[i].isspace(): i += 1
    if i >= len(buf): break
    o, i = dec.raw_decode(buf, i); m = o.get("mnemonic", "?")
    if o.get("remoteCacheHit"): h[m] += 1; continue
    n[m] += 1; t[m] += float(str((o.get("metrics") or {}).get("executionWallTime", "0s")).rstrip("s") or 0)
print(f"{sys.argv[1]}: {sum(n.values())} spawns executed, {sum(h.values())} disk-cache hits; executed: " + ", ".join(f"{m} {c} ({t[m]:.1f} s)" for m, c in n.most_common(14)) + ("; hits: " + ", ".join(f"{m} {c}" for m, c in h.most_common(6)) if h else ""))
