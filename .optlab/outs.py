import json, sys, collections
# outs.py EXECLOG NAME: files each DartKernel / DartOutlineStable spawn wrote (actualOutputs), and one module's list
t = open(sys.argv[1], encoding="utf-8").read(); d = json.JSONDecoder(); i = 0; c = collections.defaultdict(collections.Counter); ex = None
while t[i:].strip():
    while t[i].isspace(): i += 1
    e, i = d.raw_decode(t, i); m = e.get("mnemonic", "")
    if m.startswith("DartKernel") or m == "DartOutlineStable":
        o = [x.get("path", "") for x in (e.get("actualOutputs") or [])]; c[m][len(o)] += 1
        if m == "DartKernel" and ex is None and any("/l1/" in p for p in o): ex = o
print(f"- {sys.argv[2]}: files per spawn (count: spawns): " + "; ".join(f"{m} {dict(v)}" for m, v in sorted(c.items())))
print(f"  one module (l1): " + ", ".join(p.split("/bin/", 1)[-1] for p in (ex or [])))
