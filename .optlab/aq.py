#!/usr/bin/env python3
"""Registered actions of an `aquery --output=jsonproto` by mnemonic, and what one arm registers that another does not (lane L2).

aq.py rows A.json [MNEMONIC...]          one line per action of the mnemonics: label, configuration, aspects, primary output
aq.py diff A.json B.json NAME [MNEMONIC...]
    counts per mnemonic in both; the (label, configuration, output) of the mnemonics' actions B has beyond A, with the aspect
    path that registered them; outputs registered more than once in one file (two aspect paths sharing an action).
"""
import collections, json, sys


def load(path):
    j = json.load(open(path))
    frags = {f["id"]: f for f in j.get("pathFragments", [])}

    def path_of(fid):
        parts = []
        while fid:
            f = frags[fid]; parts.append(f["label"]); fid = f.get("parentId")
        return "/".join(reversed(parts))
    arts = {a["id"]: path_of(a["pathFragmentId"]) for a in j.get("artifacts", [])}
    targets = {t["id"]: t["label"] for t in j.get("targets", [])}
    confs = {c["id"]: c.get("mnemonic", "?") + ":" + c.get("checksum", "")[:8] for c in j.get("configuration", [])}
    asps = {}
    for a in j.get("aspectDescriptors", []):
        ps = ",".join(f"{p['key']}={p.get('value', '')}" for p in a.get("parameters", []))
        asps[a["id"]] = a["name"].rsplit("%", 1)[-1] + (f"({ps})" if ps else "")
    rows = []
    for a in j.get("actions", []):
        out = arts.get(a.get("primaryOutputId")) or (arts.get(a["outputIds"][0]) if a.get("outputIds") else "?")
        rows.append(dict(mn=a["mnemonic"], label=targets.get(a.get("targetId"), "?"), conf=confs.get(a.get("configurationId"), "?"),
                         asp=" > ".join(asps.get(i, "?") for i in a.get("aspectDescriptorIds", [])) or "(rule)", out=out))
    return rows


def main():
    cmd = sys.argv[1]
    if cmd == "rows":
        mns = set(sys.argv[3:])
        for r in load(sys.argv[2]):
            if not mns or r["mn"] in mns: print(f"{r['mn']}\t{r['label']}\t{r['conf']}\t{r['asp']}\t{r['out']}")
        return
    a, b, name = load(sys.argv[2]), load(sys.argv[3]), sys.argv[4]
    mns = set(sys.argv[5:]) or {r["mn"] for r in a + b}
    ca, cb = collections.Counter(r["mn"] for r in a), collections.Counter(r["mn"] for r in b)
    print(f"### {name}: {len(a)} -> {len(b)} actions; " + ", ".join(f"{m} {ca[m]} -> {cb[m]}" for m in sorted(mns) if ca[m] != cb[m]))
    key = lambda r: (r["mn"], r["label"], r["conf"], r["out"])
    ka = collections.Counter(key(r) for r in a if r["mn"] in mns)
    extra = collections.defaultdict(list)
    for r in b:
        if r["mn"] in mns: extra[key(r)].append(r["asp"])
    more = [(k, v) for k, v in extra.items() if len(v) > ka.get(k, 0)]
    print(f"- {sum(len(v) - ka.get(k, 0) for k, v in more)} actions of B beyond A, at {len(more)} (mnemonic, label, configuration, output):")
    for k, v in sorted(more)[:12]:
        print(f"  - {k[0]} {k[1]} [{k[2]}] {k[3].rsplit('/', 2)[-2:]} x{len(v)} in B (x{ka.get(k, 0)} in A): " + " | ".join(sorted(set(v))))
    for nm, rows in (("A", a), ("B", b)):
        c = collections.Counter(key(r) for r in rows if r["mn"] in mns); d = [k for k, n in c.items() if n > 1]
        print(f"- {nm}: {len(d)} outputs registered more than once" + (": e.g. " + str(d[0]) if d else ""))
    less = [k for k in ka if k not in extra]
    print(f"- {len(less)} of A's (mnemonic, label, configuration, output) not in B" + (": e.g. " + str(sorted(less)[0]) if less else ""))
    confs = lambda rows: collections.Counter(r["conf"] for r in rows if r["mn"] in mns)
    print(f"- configurations of these actions: A {dict(confs(a))}; B {dict(confs(b))}")


if __name__ == "__main__":
    main()
