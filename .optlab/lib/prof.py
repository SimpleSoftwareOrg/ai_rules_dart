"""prof.py PROFILE.json.gz [--top N] [--packages]: per-mnemonic seconds, critical path, package loading."""
import gzip, json, sys, collections
f = sys.argv[1]; top = int(sys.argv[sys.argv.index("--top") + 1]) if "--top" in sys.argv else 30
ev = json.load(gzip.open(f))["traceEvents"]
m = collections.defaultdict(list); cp = []; pk = []; ph = []
for e in ev:
    if e.get("ph") != "X": continue
    c = e.get("cat"); d = e.get("dur", 0) / 1e6; a = e.get("args") or {}
    if c == "action processing" and a.get("mnemonic"): m[a["mnemonic"]].append((d, e["name"], e["ts"]))
    elif c == "critical path component": cp.append((e["ts"], d, e["name"]))
    elif c == "package creation": pk.append((d, e["name"]))
    elif c == "build phase marker": ph.append((e["ts"] / 1e6, e["name"]))
def span(v):
    t = 0; end = None
    for s, e in sorted((x[2], x[2] + x[0] * 1e6) for x in v):
        if end is None or s > end: t += e - s; end = e
        elif e > end: t += e - end; end = e
    return t / 1e6
print(f"#### {f}\n\n| mnemonic | n | sum s | span s | median s | max s |\n|---|---|---|---|---|---|")
for k, v in sorted(m.items(), key=lambda x: -sum(y[0] for y in x[1]))[:top]:
    ds = sorted(x[0] for x in v); print(f"| {k} | {len(v)} | {sum(ds):.2f} | {span(v):.2f} | {ds[len(ds)//2]:.3f} | {ds[-1]:.2f} |")
print("\ncritical path (%.2f s):" % sum(x[1] for x in cp))
for t, d, n in sorted(cp):
    if d >= 0.005: print(f"- {d:.3f} s {n[:170]}")
if "--packages" in sys.argv:
    print("\npackages:"); [print(f"- {d:.3f} s {n}") for d, n in sorted(pk, reverse=True)[:8]]
print()
