"""editlog.py NAME=LOG.json ...: builds in order (the first one clean). For every later build, each spawn that ran is
classed by its outputs against what the same paths held before: `same` (every output byte-identical: the action re-ran
for nothing that reached its result) or `new`. Prints per build a table per mnemonic, and the `same` spawns with the
inputs that changed (why it re-ran). Memory: paths are interned, inputs kept as {path: hash} per action key."""
import json, sys, collections

dec = json.JSONDecoder()
out_hash = {}  # output path -> last hash
inputs_of = {}  # action key (sorted output paths) -> {input path: hash}
I = sys.intern


def spawns(f):
    s = open(f).read(); i = 0; n = len(s)
    while i < n:
        while i < n and s[i].isspace(): i += 1
        if i >= n: break
        o, i = dec.raw_decode(s, i); yield o


def sec(x): return float((x or "0s").rstrip("s"))


for k, arg in enumerate(sys.argv[1:]):
    name, f = arg.split("=", 1)
    rows = collections.defaultdict(lambda: [0, 0, 0.0, 0.0])
    same_list = []
    for o in spawns(f):
        outs = {I(x["path"]): x.get("digest", {}).get("hash", "") for x in o.get("actualOutputs", [])}
        key = tuple(sorted(o.get("listedOutputs") or outs.keys()))
        ins = {I(x["path"]): x.get("digest", {}).get("hash", "") for x in o.get("inputs", [])}
        t = sec(o.get("metrics", {}).get("totalTime"))
        m = o.get("mnemonic", "?")
        same = k > 0 and bool(outs) and all(out_hash.get(p) == h for p, h in outs.items())
        r = rows[m]; r[0] += 1; r[2] += t
        if same:
            r[1] += 1; r[3] += t
            old = inputs_of.get(key, {})
            changed = sorted(p for p, h in ins.items() if old.get(p) != h)
            same_list.append((t, m, o.get("targetLabel", ""), len(ins), changed))
        out_hash.update(outs); inputs_of[key] = ins
    if k == 0:
        print(f"#### {name}: {sum(r[0] for r in rows.values())} spawns, {sum(r[2] for r in rows.values()):.1f} s summed\n")
        print("| mnemonic | spawns | summed s |\n|---|---|---|")
        for m, r in sorted(rows.items(), key=lambda x: -x[1][2])[:40]: print(f"| {m} | {r[0]} | {r[2]:.2f} |")
        print(); continue
    tot = [sum(r[i] for r in rows.values()) for i in range(4)]
    print(f"#### {name}: {tot[0]} spawns ran ({tot[2]:.2f} s summed); {tot[1]} of them ({tot[3]:.2f} s) left every output as it was\n")
    print("| mnemonic | ran | same output | s summed | s of the same-output ones |\n|---|---|---|---|---|")
    for m, r in sorted(rows.items(), key=lambda x: -x[1][2]): print(f"| {m} | {r[0]} | {r[1]} | {r[2]:.2f} | {r[3]:.2f} |")
    if same_list:
        print("\nsame output, longest first (target: changed inputs of the action, of all):")
        for t, m, lab, n, ch in sorted(same_list, key=lambda x: -x[0])[:25]:
            print(f"- {t:.3f} s {m} {lab}: {len(ch)}/{n} changed: {', '.join(c[-90:] for c in ch[:4])}")
    print()
