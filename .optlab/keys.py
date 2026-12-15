#!/usr/bin/env python3
"""keys.py NAME A.json B.json [--same] [--all]: two execution logs (--execution_log_json_file) of the same build, spawns matched by
their outputs.

Default (shared cache): B was built against the disk cache A filled. Per mnemonic: spawns, disk-cache hits, misses; for every miss
the part of its key that differs from A's spawn with the same outputs (arguments, environment, input paths or digests, platform),
or "no spawn with these outputs in A" (another output path, e.g. a configuration hash), or "same key" (then it is not cacheable).
--same (determinism): A and B ran the same build without a cache. Lists the spawns whose key parts are equal but whose outputs differ.
--all: also mnemonics that are not Dart's. KEYS_NORM=1 folds every bazel-out/<configuration>/ into one before matching. Writes NAME.json beside the summary in $OUT."""
import collections, json, os, sys

def spawns(path):
    text = open(path).read(); dec = json.JSONDecoder(); i = 0; out = []
    while True:
        while i < len(text) and text[i] in " \n\r\t": i += 1
        if i >= len(text): return out
        e, i = dec.raw_decode(text, i); out.append(e)

_CFG = __import__("re").compile(r"bazel-out/[^/]+/")
def _n(p): return _CFG.sub("bazel-out/X/", p) if os.environ.get("KEYS_NORM") else p

def norm(e):
    if os.environ.get("KEYS_NORM"):  # configurations folded: match spawns of -c opt with those of fastbuild
        for x in e.get("inputs", []) + e.get("actualOutputs", []): x["path"] = _n(x["path"])
        e["listedOutputs"] = [_n(p) for p in e.get("listedOutputs") or []]
    ins = {x["path"]: x.get("digest", {}).get("hash", "dir" if x.get("isDirectory") else x.get("symlinkTargetPath", "")) for x in e.get("inputs", [])}
    outs = {x["path"]: x.get("digest", {}).get("hash", "") for x in e.get("actualOutputs", [])}
    listed = e.get("listedOutputs") or sorted(outs)
    runner = e.get("runner", "")
    hit = bool(e.get("remoteCacheHit") or e.get("cacheHit")) or "cache hit" in runner
    env = {x["name"]: x.get("value", "") for x in e.get("environmentVariables", [])}
    plat = json.dumps(e.get("platform", {}), sort_keys=True)
    return dict(m=e.get("mnemonic", "?"), key=tuple(sorted(listed)), args=e.get("commandArgs", []), env=env, ins=ins, outs=outs,
                hit=hit, runner=runner, digest=json.dumps(e.get("digest", {}), sort_keys=True), plat=plat, label=e.get("targetLabel", ""),
                cacheable=e.get("cacheable", None), remotable=e.get("remotable", None), status=e.get("status", ""), exit=e.get("exitCode", 0))

def short(s, n=160): s = str(s); return s if len(s) <= n else s[:n] + "..."

def diff(a, b):
    """The key parts of b that differ from a, as short strings; [] when the key is the same."""
    r = []
    if a["args"] != b["args"]:
        k = next((i for i, (x, y) in enumerate(zip(a["args"], b["args"])) if x != y), min(len(a["args"]), len(b["args"])))
        r.append(f"args (#{k}: {short(a['args'][k] if k < len(a['args']) else '-', 120)} -> {short(b['args'][k] if k < len(b['args']) else '-', 120)})")
    if a["env"] != b["env"]:
        r.append("env (" + ", ".join(f"{n}: {short(a['env'].get(n), 60)} -> {short(b['env'].get(n), 60)}" for n in sorted(set(a["env"]) | set(b["env"])) if a["env"].get(n) != b["env"].get(n)) + ")")
    oa, ob = set(a["ins"]) - set(b["ins"]), set(b["ins"]) - set(a["ins"])
    dd = sorted(p for p in set(a["ins"]) & set(b["ins"]) if a["ins"][p] != b["ins"][p])
    if oa or ob: r.append(f"input paths (only A {len(oa)}: {short(sorted(oa)[:2])}; only B {len(ob)}: {short(sorted(ob)[:2])})")
    if dd: r.append(f"input digests ({len(dd)}: {short(dd[:3], 300)})")
    if a["plat"] != b["plat"]: r.append(f"platform ({short(a['plat'])} -> {short(b['plat'])})")
    return r

def main():
    name, pa, pb = sys.argv[1:4]; same = "--same" in sys.argv; every = "--all" in sys.argv
    A = {}; B = [norm(e) for e in spawns(pb)]
    for e in spawns(pa):
        n = norm(e); A.setdefault(n["key"], n)
    mine = lambda m: every or m.startswith("Dart") or m in ("TestRunner",)
    per = collections.defaultdict(lambda: collections.Counter()); reasons = collections.defaultdict(collections.Counter); examples = {}
    runners = collections.Counter(b["runner"] for b in B); other = collections.Counter()
    rows = []
    for b in B:
        if not mine(b["m"]):
            other[(b["m"], b["hit"])] += 1; continue
        c = per[b["m"]]; c["spawns"] += 1
        a = A.get(b["key"])
        if same:
            if a is None: c["no counterpart"] += 1; reasons[b["m"]]["no spawn with these outputs in A"] += 1; continue
            d = diff(a, b)
            if d:
                c["other key"] += 1; why = d[0].split(" (")[0]; reasons[b["m"]]["key differs: " + why] += 1; examples.setdefault((b["m"], "key differs: " + why), (b["label"], d))
                continue
            bad = sorted(p for p in set(a["outs"]) & set(b["outs"]) if a["outs"][p] != b["outs"][p])
            if bad:
                c["same key, other output"] += 1; reasons[b["m"]]["SAME KEY, OTHER OUTPUT"] += 1
                examples.setdefault((b["m"], "SAME KEY, OTHER OUTPUT"), (b["label"], bad[:4])); rows.append(dict(m=b["m"], label=b["label"], outputs=bad))
            else: c["same output"] += 1
            continue
        if b["hit"]: c["hits"] += 1; continue
        c["misses"] += 1
        if a is None: why = "no spawn with these outputs in A"; ex = (b["label"], [short(b["key"][:2], 300)])
        else:
            d = diff(a, b)
            why = ("key differs: " + " + ".join(x.split(" (")[0] for x in d)) if d else f"same key, ran anyway (cacheable {b['cacheable']}, remotable {b['remotable']}, A ran by {a['runner']}, status {b['status']} {b['exit']})"
            ex = (b["label"], d)
        reasons[b["m"]][why] += 1; examples.setdefault((b["m"], why), ex); rows.append(dict(m=b["m"], label=b["label"], why=why, detail=ex[1]))
    cols = ["spawns", "same output", "same key, other output", "other key", "no counterpart"] if same else ["spawns", "hits", "misses"]
    t = [f"#### {name}", "", "| mnemonic | " + " | ".join(cols) + " | why |", "|---" * (len(cols) + 2) + "|"]
    for m in sorted(per, key=lambda m: -per[m]["spawns"]):
        t.append(f"| {m} | " + " | ".join(str(per[m][c]) for c in cols) + " | " + "; ".join(f"{n}x {w}" for w, n in reasons[m].most_common()) + " |")
    tot = collections.Counter(); [tot.update(c) for c in per.values()]
    t.append("| all of these | " + " | ".join(str(tot[c]) for c in cols) + " | |")
    t += ["", f"runners in B: {dict(runners.most_common())}", f"other mnemonics in B (mnemonic, hit): {dict(other.most_common(12))}", ""]
    if examples:
        t.append("examples:")
        for (m, w), (lab, d) in list(examples.items())[:40]: t.append(f"- {m} {short(lab, 80)}: {w}: {short(d, 700)}")
    t.append("")
    print("\n".join(t)); open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write("\n".join(t) + "\n")
    json.dump(dict(per={m: dict(c) for m, c in per.items()}, reasons={m: dict(c) for m, c in reasons.items()}, rows=rows[:3000]),
              open(os.path.join(os.environ.get("OUT", "."), "keys-" + "".join(ch if ch.isalnum() else "_" for ch in name) + ".json"), "w"), indent=1)

if __name__ == "__main__":
    main()
