#!/usr/bin/env python3
"""kcheck.py A_OUTPUT_PATH B_OUTPUT_PATH: compares two output trees (bazel info output_path) of the same workspace.
1. every module (.kmod/index.json): each kernel's bytes (whole .dill, or the slice of a bundle k<n>.bin) with its key,
   defines and imports; 2. every other .dill under bin (linked kernels of binaries and tests, outlines); 3. file counts."""
import hashlib, json, os, sys, collections
def trees(root):
    for cfg in sorted(os.listdir(root)):
        b = os.path.join(root, cfg, "bin")
        if os.path.isdir(b) and "-exec" not in cfg: yield b
def scan(root):
    mods, dills, files = {}, {}, collections.Counter()
    for b in trees(root):
        for d, ds, fs in os.walk(b):
            rd = os.path.relpath(d, b).replace("\\", "/")
            for f in fs:
                files["kmod" if ".kmod" in rd else "other"] += 1
            if d.endswith(".kmod") and "index.json" in fs:
                ix = json.load(open(os.path.join(d, "index.json"), encoding="utf-8")); k = {}
                for s in ix["sccs"]:
                    data = open(os.path.join(d, s.get("bundle") or s["dill"]), "rb").read()
                    if s.get("bundle"): data = data[s["offset"]:s["offset"] + s["length"]]
                    k[s["dill"]] = (hashlib.sha256(data).hexdigest(), tuple(s["defines"]), tuple(sorted(s["imports"])))
                mods[rd] = (ix.get("version"), k)
            elif ".kmod" not in rd:
                for f in fs:
                    if f.endswith(".dill"): dills[rd + "/" + f] = hashlib.sha256(open(os.path.join(d, f), "rb").read()).hexdigest()
    return mods, dills, files
a, b = scan(sys.argv[1]), scan(sys.argv[2]); bad = 0
ka = sum(len(v[1]) for v in a[0].values()); vers = lambda m: dict(collections.Counter(v[0] for v in m.values()))
same_k = sum(1 for m in a[0] if m in b[0] and a[0][m][1] == b[0][m][1])
print(f"- modules {len(a[0])} / {len(b[0])}, index versions {vers(a[0])} / {vers(b[0])}; kernels {ka}; modules whose every kernel (bytes, key, defines, imports) is equal: {same_k}/{len(a[0])}")
same_d = sum(1 for p in a[1] if b[1].get(p) == a[1][p])
print(f"- other .dill files (linked kernels, outlines) {len(a[1])} / {len(b[1])}, byte-identical {same_d}")
print(f"- files under bin: .kmod {a[2]['kmod']} / {b[2]['kmod']}, other {a[2]['other']} / {b[2]['other']}")
if same_k != len(a[0]) or len(a[0]) != len(b[0]) or same_d != len(a[1]) or len(a[1]) != len(b[1]):
    print("DIFFER:", [m for m in a[0] if a[0][m][1] != b[0].get(m, (0, {}))[1]][:5], [p for p in a[1] if b[1].get(p) != a[1][p]][:5]); sys.exit(1)
