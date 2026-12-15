#!/usr/bin/env python3
"""sizes.py TITLE OUTPUT_BASE_BAZEL_OUT PRODUCT...: what a build left in bazel-out against what its product holds.
Regular files (bytes, count), symlinks and directories; bytes by kind (pattern of the path) and by the largest directories
three levels under bin/; content stored more than once (files of 64 KiB and more, by SHA-256), with the bytes the extra
copies take; and each PRODUCT path (followed through symlinks)."""
import collections, hashlib, os, re, sys
title, root = sys.argv[1:3]; products = sys.argv[3:]
KINDS = [("runfiles tree", r"\.runfiles(/|_manifest$)"), ("kernel module/outline dirs", r"\.(kmod|koutline|koutline\.raw|klib)(/|$)"),
         ("kernel .dill", r"\.dill$"), ("flutter_assets", r"/flutter_assets/"), ("dart2js/dart2wasm output", r"_(dart2js|wasm)/|main\.dart\.(js|wasm|mjs)"),
         ("web bundle dirs", r"_web/"), ("C/C++ objects and libs", r"\.(o|pic\.o|a|pic\.a|so|d)$"), ("AOT (app.so / snapshots)", r"(libapp\.so|\.snapshot|_aot)"),
         ("engine / ICU copies", r"(libflutter|icudtl)"), ("params / manifests / logs", r"\.(params|json|txt|list|manifest|unused_inputs|env|deps)$")]
pat = [(k, re.compile(p)) for k, p in KINDS]
reg = 0; nreg = 0; nlink = 0; ndir = 0; kind = collections.Counter(); kcount = collections.Counter(); dirs = collections.Counter(); big = []
for d, ds, fs in os.walk(root):
    ndir += len(ds)
    for f in fs:
        p = os.path.join(d, f)
        if os.path.islink(p): nlink += 1; continue
        try: s = os.stat(p).st_size
        except OSError: continue
        reg += s; nreg += 1; rel = os.path.relpath(p, root)
        k = next((k for k, r in pat if r.search(rel)), "other"); kind[k] += s; kcount[k] += 1
        parts = rel.split("/"); dirs["/".join(parts[:4])] += s
        if s >= 65536: big.append((s, p))
print(f"### {title}\n\n{reg / 1e6:.1f} MB in {nreg} regular files, {nlink} symlinks, {ndir} directories under {root}\n")
print("| kind | MB | files |\n|---|---|---|")
for k, v in kind.most_common(): print(f"| {k} | {v / 1e6:.1f} | {kcount[k]} |")
print("\n| largest directories (3 levels under bazel-out) | MB |\n|---|---|")
for k, v in dirs.most_common(15): print(f"| {k} | {v / 1e6:.1f} |")
h = collections.defaultdict(list)
for s, p in big:
    x = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): x.update(b)
    h[(x.hexdigest(), s)].append(os.path.relpath(p, root))
dup = sorted(((s * (len(l) - 1), s, l) for (_, s), l in h.items() if len(l) > 1), reverse=True)
print(f"\nContent stored more than once (files >= 64 KiB): {sum(x[0] for x in dup) / 1e6:.1f} MB in extra copies, {len(dup)} contents\n")
for w, s, l in dup[:12]: print(f"- {s / 1e6:.1f} MB x {len(l)}: " + ", ".join(l[:4]))
for p in products:
    t = 0; n = 0
    for d, _, fs in os.walk(p, followlinks=True):
        for f in fs:
            try: t += os.stat(os.path.join(d, f)).st_size; n += 1
            except OSError: pass
    if os.path.isfile(p): t = os.stat(p).st_size; n = 1
    print(f"\nproduct {p}: {t / 1e6:.1f} MB in {n} files")
print()
