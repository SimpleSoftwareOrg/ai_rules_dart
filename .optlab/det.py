#!/usr/bin/env python3
"""det.py keys TITLE FIRST.json SECOND.json: the spawns of SECOND (another checkout, same disk cache as FIRST) that were not
cache hits, matched with FIRST's by their outputs. For each: do the inputs differ (then name them), the arguments, the
environment, and are the outputs the same anyway? Grouped by mnemonic, with the first differing argument as an example.
det.py same TITLE FIRST.json AGAIN.json: spawns run in both with equal inputs, arguments and environment whose outputs differ
(non-determinism), by mnemonic, with the differing output paths.
det.py sizes TITLE EXEC.json: bytes each mnemonic wrote (outputs of spawns, cache hits too), largest first."""
import collections, json, re, sys

def spawns(path):
    dec = json.JSONDecoder(); buf = open(path).read(); i = 0
    while True:
        while i < len(buf) and buf[i].isspace(): i += 1
        if i >= len(buf): return
        o, i = dec.raw_decode(buf, i); yield o

def norm(o):
    return {
        "m": o.get("mnemonic", "?"), "t": o.get("targetLabel", ""), "hit": bool(o.get("remoteCacheHit")),
        "cacheable": o.get("cacheable", True), "remotable": o.get("remotable", True),
        "args": o.get("commandArgs", []), "env": {e["name"]: e["value"] for e in o.get("environmentVariables", [])},
        "in": {x["path"]: (x.get("digest") or {}).get("hash", "dir" if x.get("isDirectory") else "") for x in o.get("inputs", [])},
        "out": {x["path"]: (x.get("digest") or {}).get("hash", "") for x in o.get("actualOutputs", [])},
        "size": {x["path"]: int((x.get("digest") or {}).get("sizeBytes", 0)) for x in o.get("actualOutputs", [])},
        "key": tuple(sorted(o.get("listedOutputs", []))),
        "platform": json.dumps(o.get("platform", {}), sort_keys=True),
    }

def index(path):
    d = {}
    for o in spawns(path):
        n = norm(o); d[n["key"]] = n
    return d

def first_diff(a, b):
    for k, (x, y) in enumerate(zip(a, b)):
        if x != y: return f"arg {k}: {x[:160]!r} -> {y[:160]!r}"
    return f"length {len(a)} -> {len(b)}" if len(a) != len(b) else ""

def keys(title, f1, f2):
    one, two = index(f1), index(f2)
    miss = [s for s in two.values() if not s["hit"]]
    print(f"### {title}\n\n{len(two)} spawns in the second checkout, {len(two) - len(miss)} disk-cache hits, {len(miss)} ran again\n")
    groups = collections.defaultdict(list)
    for s in miss:
        f = one.get(s["key"])
        if f is None: groups[(s["m"], "no counterpart in the first build")].append(s); continue
        why = []
        if not s["cacheable"] or not s["remotable"]: why.append("not cacheable/remotable")
        di = [p for p in set(f["in"]) | set(s["in"]) if f["in"].get(p) != s["in"].get(p)]
        if di: why.append("inputs differ")
        if f["args"] != s["args"]: why.append("arguments differ")
        if f["env"] != s["env"]: why.append("environment differs")
        if f["platform"] != s["platform"]: why.append("platform differs")
        same = f["out"] == s["out"]
        why.append("outputs SAME" if same else "outputs differ")
        s["_d"] = (di, f); groups[(s["m"], ", ".join(why))].append(s)
    print("| mnemonic | why it ran again | spawns | example |\n|---|---|---|---|")
    for (m, why), l in sorted(groups.items(), key=lambda x: -len(x[1])):
        ex = ""
        s = l[0]
        if "_d" in s:
            di, f = s["_d"]
            if "arguments differ" in why: ex = first_diff(f["args"], s["args"])
            elif "environment differs" in why: ex = "; ".join(f"{k}: {f['env'].get(k)!r} -> {s['env'].get(k)!r}" for k in set(f["env"]) | set(s["env"]) if f["env"].get(k) != s["env"].get(k))[:300]
            elif di: ex = f"{len(di)} inputs, e.g. " + ", ".join(sorted(di)[:3])
        print(f"| {m} | {why} | {len(l)} | {s['t']} {ex} |".replace("\n", " "))
    print()

def same(title, f1, f2):
    one, two = index(f1), index(f2); groups = collections.defaultdict(list); n = 0
    for k, s in two.items():
        f = one.get(k)
        if f is None or s["hit"] or f["in"] != s["in"] or f["args"] != s["args"] or f["env"] != s["env"]: continue
        n += 1
        if f["out"] != s["out"]: groups[s["m"]].append((s["t"], sorted(p for p in s["out"] if f["out"].get(p) != s["out"].get(p))))
    print(f"### {title}\n\n{n} spawns ran in both with equal inputs, arguments and environment; {sum(len(v) for v in groups.values())} wrote different bytes\n")
    for m, l in sorted(groups.items(), key=lambda x: -len(x[1])):
        print(f"- {m}: {len(l)} spawns, e.g. {l[0][0]}: " + ", ".join(l[0][1][:4]))
    print()

def sizes(title, f):
    b = collections.Counter(); c = collections.Counter(); files = collections.Counter()
    for o in spawns(f):
        n = norm(o); b[n["m"]] += sum(n["size"].values()); c[n["m"]] += 1; files[n["m"]] += len(n["size"])
    tot = sum(b.values())
    print(f"### {title}\n\n{tot / 1e6:.1f} MB written by {sum(c.values())} spawns ({sum(files.values())} files)\n\n| mnemonic | MB | spawns | files |\n|---|---|---|---|")
    for m, v in b.most_common(25): print(f"| {m} | {v / 1e6:.1f} | {c[m]} | {files[m]} |")
    print()

{"keys": keys, "same": same, "sizes": sizes}[sys.argv[1]](*sys.argv[2:])
