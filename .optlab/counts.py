#!/usr/bin/env python3
"""Actions of a build by mnemonic from its build metrics: counts.py LABEL=BEP.json... ; registered / run."""
import json, sys
T = {}
for a in sys.argv[1:]:
    n, f = a.split("=", 1); T[n] = {}
    for l in open(f):
        e = json.loads(l)
        if "buildMetrics" in e:
            s = e["buildMetrics"]["actionSummary"]; T[n]["all actions"] = (int(s.get("actionsCreated", 0)), int(s.get("actionsExecuted", 0)))
            for d in s.get("actionData", []): T[n][d["mnemonic"]] = (int(d.get("actionsCreated", 0)), int(d.get("actionsExecuted", 0)))
print("| registered / run | " + " | ".join(T) + " |\n" + "|---" * (len(T) + 1) + "|")
for m in sorted({m for t in T.values() for m in t}, key=lambda m: -max(t.get(m, (0, 0))[0] for t in T.values())):
    if m in ("all actions", "Genrule") or m.startswith("Dart"): print(f"| {m} | " + " | ".join("%d / %d" % t.get(m, (0, 0)) for t in T.values()) + " |")
