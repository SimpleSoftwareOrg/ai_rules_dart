"""A Bazel JSON profile by phase: phases, repositories fetched, actions by mnemonic, the critical path. Usage: prof.py PROFILE.gz [TOP]"""
import collections, gzip, json, re, sys

p = sys.argv[1]; top = int(sys.argv[2]) if len(sys.argv) > 2 else 15
d = json.load(gzip.open(p)); ev = d["traceEvents"] if isinstance(d, dict) else d
X = [e for e in ev if e.get("ph") == "X" and "dur" in e]
t0 = min(e["ts"] for e in ev if "ts" in e); t1 = max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e)
print(f"  wall {(t1 - t0) / 1e6:.2f} s")
# phases: the build phase markers are instants; each phase lasts until the next
ph = sorted((e["ts"], e["name"]) for e in ev if e.get("cat") == "build phase marker")
ph.append((t1, "end"))
print("  phases: " + " | ".join(f"{n} {(ph[i + 1][0] - t) / 1e6:.2f} s" for i, (t, n) in enumerate(ph[:-1])))
# repositories
repo = collections.defaultdict(float)
for e in X:
    if e.get("cat") == "Starlark repository function call": repo[e["name"]] = max(repo[e["name"]], e["dur"] / 1e6)
if repo:
    print(f"  {len(repo)} repositories fetched, {sum(repo.values()):.1f} s summed")
    for k, v in sorted(repo.items(), key=lambda x: -x[1])[:top]: print(f"    {v:7.2f} s  {k[:120]}")
# downloads
dl = [e for e in X if "download" in e.get("name", "").lower() or e.get("cat") == "Fetching repository"]
if dl: print(f"  {len(dl)} download events, {sum(e['dur'] for e in dl) / 1e6:.1f} s summed")
# actions by mnemonic
act = collections.defaultdict(lambda: [0, 0.0])
for e in X:
    if e.get("cat") in ("action processing", "Action processing"):
        a = e.get("args") or {}; m = a.get("mnemonic") or re.split(r"[ :]", e.get("name", "?"))[0]
        act[m][0] += 1; act[m][1] += e["dur"] / 1e6
if act:
    print(f"  {sum(v[0] for v in act.values())} actions, {sum(v[1] for v in act.values()):.1f} s summed")
    for k, (n, s) in sorted(act.items(), key=lambda x: -x[1][1])[:top]: print(f"    {n:6d} {s:8.2f} s  {k}")
# processes started, worker requests
sub = collections.Counter(e.get("cat") for e in X if e.get("cat") in ("local action execution", "subprocess", "worker execution", "Worker execution", "sandbox setup", "Sandbox creation"))
if sub: print("  " + ", ".join(f"{k}: {n}" for k, n in sub.items()))
# critical path
cp = [e for e in X if e.get("cat") == "critical path component"]
if cp:
    print(f"  critical path {sum(e['dur'] for e in cp) / 1e6:.2f} s over {len(cp)} actions; longest:")
    for e in sorted(cp, key=lambda e: -e["dur"])[:8]: print(f"    {e['dur'] / 1e6:7.2f} s  {e['name'][:110]}")
# categories, for anything the above misses
cats = collections.defaultdict(lambda: [0, 0.0])
for e in X: c = cats[e.get("cat", "?")]; c[0] += 1; c[1] += e["dur"] / 1e6
print("  categories: " + "; ".join(f"{k} {n} / {s:.1f} s" for k, (n, s) in sorted(cats.items(), key=lambda x: -x[1][1])[:12]))
