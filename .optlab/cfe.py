"""aquery jsonproto (FlutterDart2JSCFE / FlutterDart2JS actions) on stdin: per target the argv with the target's own name
replaced by NAME, and which targets' argv are equal after that. Usage: cfe.py"""
import json, sys, collections, re
d = json.load(sys.stdin)
tgt = {t["id"]: t["label"] for t in d.get("targets", [])}
groups = collections.defaultdict(list)
for a in d.get("actions", []):
    t = tgt.get(a["targetId"], "?"); n = t.split(":")[-1]
    argv = [re.sub(r"\b" + re.escape(n) + r"\b", "NAME", x) for x in a.get("arguments", [])]
    groups[a["mnemonic"]].append((t, argv))
for m, v in groups.items():
    print(f"== {m}: {len(v)} actions")
    seen = {}
    for t, argv in v:
        k = "\x00".join(argv); seen.setdefault(k, []).append(t)
    for i, (k, ts) in enumerate(seen.items()):
        print(f"  argv class {i}: {' '.join(ts)}")
    base = v[0][1]
    for t, argv in v[1:]:
        diff = [(x, y) for x, y in zip(base, argv) if x != y] + ([("len", f"{len(base)} vs {len(argv)}")] if len(base) != len(argv) else [])
        print(f"  {v[0][0]} vs {t}: {len(diff)} differing args: " + " | ".join(f"{x[:90]} -> {y[:90]}" for x, y in diff[:8]))
