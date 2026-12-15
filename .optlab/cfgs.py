"""aquery jsonproto on stdin: for each mnemonic regex given, the actions by target and configuration (checksum, mnemonic, tool)."""
import json, sys, re, collections
d = json.load(sys.stdin)
cfg = {c["id"]: c for c in d.get("configuration", [])}
tgt = {t["id"]: t["label"] for t in d.get("targets", [])}
pf = {p["id"]: p for p in d.get("pathFragments", [])}
art = {a["id"]: a["pathFragmentId"] for a in d.get("artifacts", [])}
def path(i):
    parts = []; p = pf.get(art[i])
    while p: parts.append(p["label"]); p = pf.get(p.get("parentId"))
    return "/".join(reversed(parts))
groups = collections.defaultdict(list)
for a in d.get("actions", []):
    c = cfg.get(a.get("configurationId"), {})
    groups[(a["mnemonic"], tgt.get(a["targetId"]))].append((c.get("checksum", "?"), c.get("mnemonic", "?"), c.get("isTool", False), path(a["outputIds"][0]) if a.get("outputIds") else ""))
pairs = set()
for (m, t), v in sorted(groups.items()):
    if len({x[0] for x in v}) < 2: continue
    print(f"{m} {t}: {len(v)} configurations")
    for x in v: print(f"    {x[0][:16]} {x[1]} tool={x[2]} {x[3][:140]}")
    cs = sorted({x[0] for x in v})
    for a in cs[1:]: pairs.add((cs[0], a))
with open(sys.argv[1], "w") as f:
    for a, b in sorted(pairs): f.write(f"{a} {b}\n")
