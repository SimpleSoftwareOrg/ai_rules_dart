"""cmp.py MODE A.json B.json [LABEL]: compares two execution logs (--execution_log_json_file) of the same build.
MODE cache: B ran against the disk cache A filled (another checkout path, another output base). Every spawn of B that
  was not a cache hit is listed with why its key differs from A's spawn of the same output: arguments, environment,
  platform, input paths, input digests. A miss whose inputs are all equal is an ORIGIN (the key itself has something
  machine-specific); one with a different input digest inherits it from an upstream spawn, which is named.
MODE determinism: A and B built the same sources from nothing. Every spawn whose command and input digests are equal
  but whose outputs differ is listed (the output that differs, so a cache can never match it downstream)."""
import collections, json, sys

def load(p):
    dec = json.JSONDecoder(); s = open(p).read(); i = 0; out = {}
    while i < len(s):
        while i < len(s) and s[i].isspace(): i += 1
        if i >= len(s): break
        r, i = dec.raw_decode(s, i)
        outs = r.get("listedOutputs") or [o["path"] for o in r.get("actualOutputs", [])]
        if not outs: continue
        out[outs[0]] = {
            "mn": r.get("mnemonic", "?"), "label": r.get("targetLabel", ""), "args": r.get("commandArgs", []),
            "env": {e["name"]: e["value"] for e in r.get("environmentVariables", [])},
            "plat": json.dumps(r.get("platform", {}), sort_keys=True),
            "ins": {x["path"]: x.get("digest", {}).get("hash", "dir" if x.get("isDirectory") else "") for x in r.get("inputs", [])},
            "outs": {o["path"]: o.get("digest", {}).get("hash", "") for o in r.get("actualOutputs", [])},
            "hit": bool(r.get("cacheHit") or r.get("remoteCacheHit")), "rc": r.get("remoteCacheable"), "c": r.get("cacheable"),
            "runner": r.get("runner", ""), "wall": r.get("metrics", {}).get("executionWallTime", ""),
            "reqs": r.get("executionRequirements", r.get("platform", {}))}
    has_rc = any(s["rc"] is not None for s in out.values())
    for s in out.values(): s["cacheable"] = bool(s["rc"]) if has_rc else bool(s["c"])
    print(f"{p}: {len(out)} spawns, remoteCacheable field {'present' if has_rc else 'absent'}, cacheable {sum(s['cacheable'] for s in out.values())}, cache hits {sum(s['hit'] for s in out.values())}")
    return out

def short(v, n=220): v = str(v); return v if len(v) <= n else v[:n] + "..."

def argdiff(a, b):
    d = []
    if len(a) != len(b): d.append(f"argc {len(a)} vs {len(b)}")
    for x, y in zip(a, b):
        if x != y: d.append(f"arg {short(x, 160)!r} vs {short(y, 160)!r}")
    sa, sb = set(a), set(b)
    if len(a) != len(b): d += [f"only A: {short(x, 160)!r}" for x in list(sa - sb)[:4]] + [f"only B: {short(x, 160)!r}" for x in list(sb - sa)[:4]]
    return d[:8]

mode, fa, fb = sys.argv[1:4]; label = sys.argv[4] if len(sys.argv) > 4 else ""
A, Bl = load(fa), load(fb)
producer = {p: k for k, s in Bl.items() for p in s["outs"]}
print(f"#### {mode} {label}: A {len(A)} spawns, B {len(Bl)} spawns")
if mode == "cache":
    miss = {k: s for k, s in Bl.items() if not s["hit"]}
    by = collections.Counter(s["mn"] for s in miss.values())
    print(f"B: {len(Bl) - len(miss)} cache hits, {len(miss)} not: " + ", ".join(f"{m} {n}" for m, n in by.most_common()))
    origins = collections.defaultdict(list); inherited = collections.Counter(); notinA = 0; uncached = collections.Counter()
    for k, s in sorted(miss.items()):
        a = A.get(k)
        if a is None: notinA += 1; continue
        if not s["cacheable"] or not a["cacheable"]: uncached[s["mn"]] += 1; continue
        why = []
        why += argdiff(a["args"], s["args"])
        ek = set(a["env"]) | set(s["env"])
        why += [f"env {e}: {short(a['env'].get(e), 120)!r} vs {short(s['env'].get(e), 120)!r}" for e in sorted(ek) if a["env"].get(e) != s["env"].get(e)]
        if a["plat"] != s["plat"]: why.append(f"platform {short(a['plat'])} vs {short(s['plat'])}")
        pa, pb = set(a["ins"]), set(s["ins"])
        if pa != pb: why.append(f"input paths: only A {sorted(pa - pb)[:3]} ({len(pa - pb)}), only B {sorted(pb - pa)[:3]} ({len(pb - pa)})")
        dd = [p for p in pa & pb if a["ins"][p] != s["ins"][p]]
        if dd:
            up = [p for p in dd if p in producer]
            src = [p for p in dd if p not in producer]
            inherited[s["mn"]] += 1
            if src: why.append(f"source/external input digests differ: {sorted(src)[:4]} ({len(src)})")
            if up and not why: continue  # only upstream outputs differ: inherited
            if up: why.append(f"and {len(up)} upstream outputs differ, e.g. {sorted(up)[:2]}")
        if why: origins[(s["mn"], tuple(w.split(":")[0][:60] for w in why[:2]))].append((k, s["label"], why))
    print(f"not cache hits whose output A did not have: {notinA}; marked not cacheable (no-cache, no-remote...): " + ", ".join(f"{m} {n}" for m, n in uncached.most_common()))
    print(f"misses inherited only from an upstream output: {sum(inherited.values())}")
    print(f"ORIGIN groups: {len(origins)}")
    for (mn, _), xs in sorted(origins.items(), key=lambda i: -len(i[1])):
        k, lab, why = xs[0]
        print(f"  {mn} x{len(xs)}, e.g. {lab} -> {k}")
        for w in why[:8]: print(f"      {w}")
else:
    same_key = diff_out = 0; rows = collections.defaultdict(list)
    for k, s in Bl.items():
        a = A.get(k)
        if a is None or a["args"] != s["args"] or a["env"] != s["env"] or a["ins"] != s["ins"]: continue
        same_key += 1
        d = [p for p in s["outs"] if a["outs"].get(p) != s["outs"][p]]
        if d: diff_out += 1; rows[s["mn"]].append((s["label"], d))
    print(f"{same_key} spawns with equal command and inputs; {diff_out} of them wrote different outputs")
    for mn, xs in sorted(rows.items(), key=lambda i: -len(i[1])):
        print(f"  {mn} x{len(xs)}: e.g. {xs[0][0]}: {short(xs[0][1][:3], 400)}")
