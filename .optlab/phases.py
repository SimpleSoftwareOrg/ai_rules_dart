#!/usr/bin/env python3
"""phases.py TRACE.json.gz: the build phases of a Bazel JSON trace (start, length) and the longest kinds of event inside the
analysis phase, summed per name over all threads (nested events count twice: read it as a ranking, not a split)."""
import collections, gzip, json, sys
d = json.load(gzip.open(sys.argv[1]) if sys.argv[1].endswith(".gz") else open(sys.argv[1]))
ev = d["traceEvents"] if isinstance(d, dict) else d
marks = sorted((e["ts"], e["name"]) for e in ev if e.get("cat") == "build phase marker")
end = max(e.get("ts", 0) + e.get("dur", 0) for e in ev)
print("phases:", "; ".join(f"{n} {((marks[i + 1][0] if i + 1 < len(marks) else end) - t) / 1e6:.2f} s" for i, (t, n) in enumerate(marks)))
a0 = next((t for t, n in marks if "nalyze" in n), None); a1 = next((t for t, n in marks if t > (a0 or 0) and "nalyze" not in n), end)
if a0 is None: sys.exit()
c = collections.Counter(); k = collections.Counter()
for e in ev:
    if e.get("ph") == "X" and a0 <= e.get("ts", 0) < a1:
        c[(e.get("cat", ""), e.get("name", "")[:90])] += e.get("dur", 0); k[(e.get("cat", ""), e.get("name", "")[:90])] += 1
print("longest in the analysis phase (summed over threads):")
for (cat, n), x in c.most_common(25): print(f"  {x / 1e6:8.2f} s  {k[(cat, n)]:7d}x  [{cat}] {n}")
