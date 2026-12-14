#!/usr/bin/env python3
"""modules.py TITLE BAZEL_OUT_DIR test|app [BASELINE.json] [--save FILE.json]
The compiled Flutter modules (`*.flutter.kmod`, `*.flutter.koutline`) of hosted and SDK packages under
BAZEL_OUT_DIR/*/bin/external (run `bazel clean` before the build, so that all of it is of one build): their number, bytes, bytes as one tar.gz, how many files name an output directory or the pub hub, and, against a
baseline, which modules have the same bytes. `app` takes the debug application's modules, `test` the others."""
import glob, hashlib, io, json, os, re, sys, tarfile
argv = sys.argv[1:]; save = argv[argv.index("--save") + 1] if "--save" in argv else None
if save: i = argv.index("--save"); del argv[i:i + 2]
title, root, kind = argv[:3]; base = json.load(open(argv[3])) if len(argv) > 3 else None
found = {}; total = named = hub = files = 0; confs = set(); buf = io.BytesIO(); tar = tarfile.open(fileobj=buf, mode="w:gz", compresslevel=6)
def key(p): # without the configuration and without the name of the pub hub, which is the user's
    return re.sub(r"(\+flutter\+)[^/]*?__", r"\1HUB__", p.split("/bin/external/", 1)[1])
for d, dirs, _ in (x for r in sorted(glob.glob(root + "/*/bin/external")) for x in os.walk(r, followlinks=True)):
    for m in sorted(dirs):
        if not m.endswith((".flutter.kmod", ".flutter.koutline")) or ("app_debug" in m) != (kind == "app"): continue
        h = hashlib.sha256(); top = os.path.join(d, m)
        for e, sub, names in os.walk(top, followlinks=True):
            sub.sort()
            for n in sorted(names):
                p = os.path.join(e, n); b = open(p, "rb").read(); rel = key(p); files += 1; total += len(b)
                named += b"bazel-out/" in b; hub += b"+flutter+" in b; h.update(os.path.relpath(p, top).encode() + b"\0" + b)
                t = tarfile.TarInfo(rel); t.size = len(b); tar.addfile(t, io.BytesIO(b))
        k = key(top); confs.add(top[len(root):].split("/bin/external/")[0].strip("/"))
        if found.get(k, h.hexdigest()) != h.hexdigest(): print("two configurations with different bytes:", k)
        found[k] = h.hexdigest()
    dirs[:] = [x for x in dirs if not x.endswith((".kmod", ".koutline", ".raw"))]
tar.close()
line = f"{title}: {len(found)} modules and outlines, {files} files, {total / 1e6:.1f} MB, {len(buf.getvalue()) / 1e6:.1f} MB as tar.gz, {named} files name bazel-out, {hub} the hub repository; configurations {sorted(confs)}"
if base is not None:
    both = sorted(set(found) & set(base)); same = [k for k in both if found[k] == base[k]]; diff = [k for k in both if found[k] != base[k]]
    line += f"; against the baseline: {len(same)} identical, {len(diff)} differ, {len(set(found) ^ set(base))} in one only" + (f" ({', '.join(os.path.basename(x) for x in diff[:6])})" if diff else "")
fl = next((v for k, v in found.items() if os.path.basename(k).startswith("flutter.") and k.endswith(".kmod")), None)
print(line + f"; package:flutter module {fl[:16] if fl else 'absent'}")
if save: json.dump(found, open(save, "w"))
if not found: sys.exit("no module found under " + root)
