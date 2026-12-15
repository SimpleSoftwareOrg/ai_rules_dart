"""aquery jsonproto on stdin -> one summary line and per-mnemonic config counts. Usage: count.py SIDE"""
import json, sys, collections
d = json.load(sys.stdin); side = sys.argv[1]
cfg = {c["id"]: c for c in d.get("configuration", [])}
tgt = {t["id"]: t["label"] for t in d.get("targets", [])}
acts = d.get("actions", [])
used = collections.Counter(a.get("configurationId") for a in acts)
tool = sum(1 for c in used if cfg.get(c, {}).get("isTool"))
print(f"{side}: {len(acts)} actions, {len(used)} configurations with actions ({tool} exec), {len(tgt)} targets with actions")
per = collections.defaultdict(set)
for a in acts:
    if a["mnemonic"] in ("DartModuleCompilerKernel", "DartModuleCompilerSnapshot"):
        per[(a["mnemonic"], tgt.get(a["targetId"]))].add(cfg.get(a["configurationId"], {}).get("mnemonic", "?"))
for (m, t), cs in sorted(per.items()): print(f"{side}:   {m} {t}: {len(cs)} configurations: {' '.join(sorted(cs))}")
mn = collections.Counter(a["mnemonic"] for a in acts)
print(f"{side}:   by mnemonic: " + ", ".join(f"{k} {v}" for k, v in mn.most_common(25)))
