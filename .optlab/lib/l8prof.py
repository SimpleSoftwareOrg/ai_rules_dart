"""l8prof.py PROFILE.json.gz: one line of JSON with what a release build spent: critical path, analysis phase, R8, the L8 family."""
import gzip, json, sys
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]
r = {"cp": 0.0, "r8": 0.0, "l8": 0.0, "l8_family": 0.0, "analysis": 0.0, "ran": []}
for e in ev:
    if e.get("ph") != "X": continue
    c = e.get("cat"); d = e.get("dur", 0) / 1e6; a = e.get("args") or {}
    if c == "critical path component": r["cp"] += d
    elif c == "action processing" and a.get("mnemonic"):
        m = a["mnemonic"]
        if m == "RdfR8": r["r8"] += d
        if m.startswith("RdfL8"):
            r["l8_family"] += d; r["ran"].append(f"{m}:{d:.2f}")
            if m == "RdfL8": r["l8"] += d
ms = sorted((e["ts"] / 1e6, e["name"]) for e in ev if e.get("cat") == "build phase marker")
for i, (t, n) in enumerate(ms):
    if "nalyz" in n and i + 1 < len(ms): r["analysis"] = ms[i + 1][0] - t
print(json.dumps({k: (round(v, 3) if isinstance(v, float) else v) for k, v in r.items()}))
