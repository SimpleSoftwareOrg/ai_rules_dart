"""perplugin.py LOG.json: the spawns of an Android build per Gradle project (target names p_<project>__<variant>...), Maven
artifact (am_/a_ repositories) or other, and per mnemonic within plugin projects: what each plugin costs and what repeats."""
import collections, json, re, sys

dec = json.JSONDecoder(); s = open(sys.argv[1]).read(); i = 0
def sec(x): return float((x or "0s").rstrip("s"))
by_owner = collections.defaultdict(lambda: [0, 0.0]); by_mn = collections.defaultdict(lambda: [0, 0.0, set(), 0])
owner_mn = collections.defaultdict(lambda: collections.defaultdict(lambda: [0, 0.0]))
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    o, i = dec.raw_decode(s, i)
    lab = o.get("targetLabel", ""); m = o.get("mnemonic", "?"); t = sec(o.get("metrics", {}).get("totalTime"))
    nin = int(o.get("metrics", {}).get("inputFiles", 0) or 0)
    p = re.search(r":p_(.+?)__", lab)
    if p: owner = "project " + p.group(1)
    elif re.search(r"@@?[^/]*(am_|android_model\+a)", lab): owner = "maven artifacts"
    elif "android_model" in lab: owner = "hub (app, tools): " + lab.split(":")[-1][:40]
    else: owner = "other: " + lab.split("//")[0][:40]
    r = by_owner[owner]; r[0] += 1; r[1] += t
    q = owner_mn[owner][m]; q[0] += 1; q[1] += t
    if p:
        b = by_mn[m]; b[0] += 1; b[1] += t; b[2].add(p.group(1)); b[3] += nin
print(f"#### {sys.argv[1]}: spawns per owner\n\n| owner | spawns | s summed | top mnemonics |\n|---|---|---|---|")
for k, r in sorted(by_owner.items(), key=lambda x: -x[1][1])[:40]:
    top = ", ".join(f"{m} {v[0]}x {v[1]:.1f}s" for m, v in sorted(owner_mn[k].items(), key=lambda x: -x[1][1])[:4])
    print(f"| {k} | {r[0]} | {r[1]:.1f} | {top} |")
print("\n| mnemonic in plugin projects | spawns | projects | s summed | input files per spawn |\n|---|---|---|---|---|")
for m, b in sorted(by_mn.items(), key=lambda x: -x[1][1]):
    print(f"| {m} | {b[0]} | {len(b[2])} | {b[1]:.1f} | {b[3] / b[0]:.0f} |")
print()
