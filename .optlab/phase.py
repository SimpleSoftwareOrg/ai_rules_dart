#!/usr/bin/env python3
"""phase.py PROFILE.gz: Bazel's analysis and execution phase seconds from a --profile."""
import gzip, json, sys
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]
ph = sorted((e["ts"] / 1e6, e["name"]) for e in ev if e.get("cat") == "build phase marker")
end = max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e) / 1e6
out = {}
for (t, n), (u, _) in zip(ph, ph[1:] + [(end, "end")]):
    k = "analysis" if n.startswith("Load and analyze") else "execution" if n.startswith(("Prepare", "Build artifacts")) else None
    if k: out[k] = out.get(k, 0) + u - t
print(", ".join(f"{k} {v:.2f} s" for k, v in out.items()) or "no phases")
