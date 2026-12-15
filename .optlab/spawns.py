#!/usr/bin/env python3
"""spawns.py LOG NAME: spawns and summed wall time per mnemonic of a JSON execution log (concatenated objects)."""
import collections, json, re, sys
t = open(sys.argv[1]).read(); d = json.JSONDecoder(); i = 0; n = collections.Counter(); w = collections.Counter()
def sec(v): m = re.fullmatch(r"([0-9.]+)s", v or ""); return float(m.group(1)) if m else 0.0
while t[i:].strip():
    while t[i].isspace(): i += 1
    e, i = d.raw_decode(t, i); m = e.get("mnemonic", "?"); n[m] += 1
    w[m] += sec(e.get("walltime")) or sec((e.get("metrics") or {}).get("totalTime")) or sec((e.get("metrics") or {}).get("executionWallTime"))
print(f"- {sys.argv[2]}: " + ", ".join(f"{m} {n[m]} ({w[m]:.2f} s)" for m, _ in w.most_common()))
