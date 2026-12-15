"""perplugin_ios.py LOG.json: the spawns of an iOS build by owner (a plugin's spoke @deps__<plugin>, a SwiftPM package
repository swift_<identity>_..., the app, the tools in exec configurations, other) and per mnemonic: what each plugin and
package costs, and which kinds of action repeat once per plugin or package."""
import collections, json, re, sys

dec = json.JSONDecoder(); s = open(sys.argv[1]).read(); i = 0
def sec(x): return float((x or "0s").rstrip("s"))
by_owner = collections.defaultdict(lambda: [0, 0.0, 0.0])
owner_mn = collections.defaultdict(lambda: collections.defaultdict(lambda: [0, 0.0]))
mn_all = collections.defaultdict(lambda: [0, 0.0, set(), 0, 0])
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    o, i = dec.raw_decode(s, i)
    lab = o.get("targetLabel", ""); m = o.get("mnemonic", "?"); met = o.get("metrics", {})
    t = sec(met.get("totalTime")); outs = o.get("actualOutputs", [])
    tool = any("-exec" in x.get("path", "") for x in outs)
    repo = re.match(r"@@?([^/]*)//", lab); repo = repo.group(1) if repo else ""
    pm = re.search(r"\+(?:deps__)([A-Za-z0-9_]+)$", repo) or re.match(r"deps__([A-Za-z0-9_]+)$", repo)
    sm = re.search(r"(?:^|\+)swift_(?:binary_)?([A-Za-z0-9.-]+?)_[0-9a-f]{16,}", repo) or re.search(r"(?:^|\+)swift_([A-Za-z0-9.-]+)", repo)
    if tool: owner = "tools (exec): " + (repo.split("+")[0] or "main")
    elif pm: owner = "plugin " + pm.group(1)
    elif sm: owner = "package " + sm.group(1)
    elif repo == "": owner = "app (main repo)"
    else: owner = "other " + repo[:50]
    r = by_owner[owner]; r[0] += 1; r[1] += t; r[2] += sum(int(x.get("digest", {}).get("sizeBytes", 0)) for x in outs) / 1e6
    q = owner_mn[owner][m]; q[0] += 1; q[1] += t
    if not tool:
        a = mn_all[m]; a[0] += 1; a[1] += t; a[2].add(owner); a[3] += int(met.get("inputFiles", 0) or 0); a[4] += int(met.get("inputBytes", 0) or 0)
tot = sum(r[1] for r in by_owner.values())
print(f"#### {sys.argv[1]}: {sum(r[0] for r in by_owner.values())} spawns, {tot:.1f} s summed, by owner\n")
print("| owner | spawns | s summed | MB out | top mnemonics |\n|---|---|---|---|---|")
for k, r in sorted(by_owner.items(), key=lambda x: -x[1][1])[:60]:
    top = ", ".join(f"{m} {v[0]}x {v[1]:.1f}s" for m, v in sorted(owner_mn[k].items(), key=lambda x: -x[1][1])[:5])
    print(f"| {k} | {r[0]} | {r[1]:.1f} | {r[2]:.1f} | {top} |")
print("\n| mnemonic (not tools) | spawns | owners | s summed | input files/spawn | input MB/spawn |\n|---|---|---|---|---|---|")
for m, a in sorted(mn_all.items(), key=lambda x: -x[1][1])[:40]:
    print(f"| {m} | {a[0]} | {len(a[2])} | {a[1]:.1f} | {a[3] / a[0]:.0f} | {a[4] / a[0] / 1e6:.1f} |")
print()
