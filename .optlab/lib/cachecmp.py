#!/usr/bin/env python3
"""cachecmp.py keys TITLE FIRST.json SECOND.json: SECOND is another checkout (other path, output base, SDK path) with the same
disk cache. A spawn's cache key is taken as its arguments, environment, platform and input digests (Bazel's JSON log does not
mark disk-cache hits). For each spawn of SECOND matched with FIRST's by its listed outputs: key equal (a cache hit), or why
not, and whether its outputs are the same anyway. A spawn whose only differing inputs are outputs that differ upstream is a
"follower"; the others are root causes. Grouped by mnemonic with an example of the difference.
cachecmp.py same TITLE FIRST.json AGAIN.json: equal key, different outputs (non-determinism), by mnemonic, with the paths."""
import collections, json, sys


def spawns(path):
    dec = json.JSONDecoder(); buf = open(path).read(); i = 0
    while True:
        while i < len(buf) and buf[i].isspace(): i += 1
        if i >= len(buf): return
        o, i = dec.raw_decode(buf, i); yield o


def norm(o):
    return {
        "m": o.get("mnemonic", "?"), "t": o.get("targetLabel", ""),
        "cacheable": o.get("cacheable", True), "remotable": o.get("remotable", True), "runner": o.get("runner", ""),
        "args": o.get("commandArgs", []), "env": {e["name"]: e["value"] for e in o.get("environmentVariables", [])},
        "in": {x["path"]: (x.get("digest") or {}).get("hash", "dir" if x.get("isDirectory") else "") for x in o.get("inputs", [])},
        "out": {x["path"]: (x.get("digest") or {}).get("hash", "") for x in o.get("actualOutputs", [])},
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
        if x != y: return f"arg {k}: {x[:200]!r} -> {y[:200]!r}"
    return f"length {len(a)} -> {len(b)}: {[x[:100] for x in (a[len(b):] or b[len(a):])[:3]]}" if len(a) != len(b) else ""


def keys(title, f1, f2):
    one, two = index(f1), index(f2)
    # Outputs that differ between the checkouts: an input among them makes a follower.
    outdiff = set()
    for k, s in two.items():
        f = one.get(k)
        if f: outdiff |= {p for p in s["out"] if f["out"].get(p) != s["out"].get(p)}
    groups = collections.defaultdict(list); hits = 0
    for k, s in two.items():
        f = one.get(k)
        if f is None: groups[(s["m"], "no counterpart in the first checkout")].append((s, "")); continue
        di = sorted(p for p in set(f["in"]) | set(s["in"]) if f["in"].get(p) != s["in"].get(p))
        own = [p for p in di if p not in outdiff]
        why = []
        if f["args"] != s["args"]: why.append("arguments")
        if f["env"] != s["env"]: why.append("environment")
        if f["platform"] != s["platform"]: why.append("platform")
        if own: why.append("inputs (own)")
        elif di: why.append("inputs (upstream only)")
        if not why:
            hits += 1
            if not s["cacheable"] or not s["remotable"]: groups[(s["m"], "key equal but not cacheable/remotable")].append((s, s["runner"]))
            continue
        same = f["out"] == s["out"]
        cls = ("follower" if why == ["inputs (upstream only)"] else "ROOT") + ": " + "+".join(why) + (" -> outputs SAME" if same else " -> outputs differ")
        if "arguments" in why: ex = first_diff(f["args"], s["args"])
        elif "environment" in why: ex = "; ".join(f"{e}: {f['env'].get(e)!r} -> {s['env'].get(e)!r}" for e in sorted(set(f["env"]) | set(s["env"])) if f["env"].get(e) != s["env"].get(e))
        elif own: ex = f"{len(own)} inputs, e.g. " + ", ".join(own[:3])
        else: ex = f"{len(di)} inputs from upstream, e.g. " + ", ".join(di[:2])
        if not same: ex += " | differing outputs: " + ", ".join(sorted(p for p in s["out"] if f["out"].get(p) != s["out"].get(p))[:3])
        groups[(s["m"], cls)].append((s, ex))
    print(f"### {title}\n\n{len(two)} spawns in the second checkout's log; {hits} with a key equal to the first's (cache hits); "
          f"{len(two) - hits} not\n\n| mnemonic | class | spawns | example (target: difference) |\n|---|---|---|---|")
    for (m, cls), l in sorted(groups.items(), key=lambda x: (not x[0][1].startswith("ROOT"), -len(x[1]))):
        s, ex = l[0]
        print(f"| {m} | {cls} | {len(l)} | {s['t']}: {ex[:700]} |".replace("\n", " "))
    print()


def same(title, f1, f2):
    one, two = index(f1), index(f2); groups = collections.defaultdict(list); n = 0; keydiff = collections.Counter()
    for k, s in two.items():
        f = one.get(k)
        if f is None: continue
        if f["in"] != s["in"] or f["args"] != s["args"] or f["env"] != s["env"]:
            keydiff[s["m"]] += 1; continue
        n += 1
        if f["out"] != s["out"]: groups[s["m"]].append((s["t"], sorted(p for p in s["out"] if f["out"].get(p) != s["out"].get(p))))
    print(f"### {title}\n\n{n} spawns ran in both with equal inputs, arguments and environment; {sum(len(v) for v in groups.values())} wrote different bytes; "
          f"key differs in the same checkout: {dict(keydiff)}\n")
    for m, l in sorted(groups.items(), key=lambda x: -len(x[1])):
        print(f"- {m}: {len(l)} spawns, e.g. {l[0][0]}: " + ", ".join(l[0][1][:4]))
    print()


if __name__ == "__main__":
    {"keys": keys, "same": same}[sys.argv[1]](*sys.argv[2:])
