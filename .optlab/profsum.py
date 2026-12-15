"""Sum Bazel JSON profiles: per profile, wall, executed actions, summed action time, module compiler actions. Usage: profsum.py P.gz..."""
import collections, gzip, json, re, sys
for p in sys.argv[1:]:
    d = json.load(gzip.open(p)); ev = d["traceEvents"] if isinstance(d, dict) else d
    X = [e for e in ev if e.get("ph") == "X" and "dur" in e]
    t0 = min(e["ts"] for e in ev if "ts" in e); t1 = max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e)
    act = collections.defaultdict(lambda: [0, 0.0])
    for e in X:
        if e.get("cat") in ("action processing", "Action processing"):
            a = e.get("args") or {}; m = a.get("mnemonic") or re.split(r"[ :]", e.get("name", "?"))[0]
            act[m][0] += 1; act[m][1] += e["dur"] / 1e6
    n = sum(v[0] for v in act.values()); s = sum(v[1] for v in act.values())
    mc = {k: v for k, v in act.items() if k.startswith("DartModuleCompiler") or k in ("DartKernel", "DartCompile", "FlutterKernelCompile")}
    cp = sum(e["dur"] for e in X if e.get("cat") == "critical path component") / 1e6
    print(f"{p.split('/')[-1]}: wall {(t1 - t0) / 1e6:.1f} s, {n} actions, {s:.1f} s summed, critical path {cp:.1f} s; " + ", ".join(f"{k} {v[0]}/{v[1]:.1f} s" for k, v in sorted(mc.items())))
