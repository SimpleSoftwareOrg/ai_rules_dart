"""prof.py PROFILE LABEL [LIMIT]: elapsed, actions by mnemonic, each action (longest first), critical path."""
import collections, gzip, json, sys
e = json.load(gzip.open(sys.argv[1]))["traceEvents"]; label = sys.argv[2]; limit = int(sys.argv[3]) if len(sys.argv) > 3 else 40
X = [x for x in e if x.get("ph") == "X"]
acts = [x for x in X if x.get("cat") == "action processing"]
# an action that was only checked against the action cache has no child event that does something; Bazel writes those with no "mnemonic"-bearing work, so look for the local work below it
work = collections.defaultdict(float)
KIND = ("local action execution", "subprocess.run", "worker execution", "remote action execution", "sandboxed", "Local execution", "disk cache", "symlink", "file")
end = max([x["ts"] + x.get("dur", 0) for x in X] or [0]) / 1e6
print(f"#### {label}: profile ends at {end:.2f} s, {len(acts)} actions processed")
m = collections.defaultdict(lambda: [0, 0.0])
for x in acts:
    k = x.get("args", {}).get("mnemonic", "?"); m[k][0] += 1; m[k][1] += x.get("dur", 0) / 1e6
print("by mnemonic: " + ", ".join(f"{k} x{n} {s:.2f} s" for k, (n, s) in sorted(m.items(), key=lambda i: -i[1][1])[:30]))
for x in sorted(acts, key=lambda x: -x.get("dur", 0))[:limit]:
    print(f"  {x.get('dur', 0) / 1e6:7.3f} s at {x['ts'] / 1e6:7.2f}  {x.get('args', {}).get('mnemonic', '?'):28s} {x['name'][:130]}")
cp = [x for x in X if x.get("cat") == "critical path component"]
print("critical path %.2f s: " % (sum(x.get("dur", 0) for x in cp) / 1e6) + "; ".join(f"{x['name'][:100]} {x.get('dur', 0) / 1e6:.2f}" for x in cp if x.get("dur", 0) > 20000))
g = [x for x in X if x.get("cat") in ("general information", "build phase marker", "Starlark user function call", "Fetching repository") and x.get("dur", 0) > 300000]
print("other: " + "; ".join(f"{x['cat'][:8]}:{x['name'][:60]} {x['dur'] / 1e6:.2f}" for x in sorted(g, key=lambda x: -x["dur"])[:14]))
