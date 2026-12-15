#!/usr/bin/env python3
"""mapcmp.py NAME=DIR...: the source maps of web bundles. Per bundle: each program file's sourceMappingURL trailer (JS) or
section (wasm), each *.map: file, sourceRoot, sources (count, schemes), sourcesContent, the sources of the app's own code
and the machine/sandbox paths any source holds (/home/, execroot, sandbox, bazel-out, /tmp/)."""
import json, os, re, sys
LEAK = re.compile(r"/home/|execroot|sandbox|bazel-out|/tmp/|/private/var|_main/")
APP = re.compile(r"(^|/)(lib/|counter)|main\.dart")
for arg in sys.argv[1:]:
    name, d = arg.split("=", 1)
    print(f"\n#### {name} ({d})")
    if not os.path.isdir(d): print("missing"); continue
    for f in sorted(os.listdir(d)):
        p = os.path.join(d, f)
        if f.startswith("main.dart.") and f.endswith((".js", ".mjs")):
            tail = open(p, "rb").read()[-300:].decode("utf-8", "replace")
            m = re.search(r"//[#@] sourceMappingURL=(\S+)", tail); print(f"{f}: {os.path.getsize(p)} B, trailer {m.group(1) if m else None}")
        elif f.endswith(".wasm"):
            b = open(p, "rb").read(); i = b.find(b"sourceMappingURL")
            print(f"{f}: {len(b)} B, sourceMappingURL section {b[i+16:i+16+80] if i >= 0 else None}")
    for root, _, files in os.walk(d):
        for f in sorted(files):
            if not f.endswith(".map"): continue
            p = os.path.join(root, f)
            try: sm = json.load(open(p))
            except Exception as e: print(f"{f}: unreadable {e}"); continue
            srcs = sm.get("sources", []); content = sm.get("sourcesContent") or []
            schemes = {}
            for s in srcs:
                k = (s.split(":", 1)[0] + ":") if re.match(r"^[a-z-]+:", s) else ("abs" if s.startswith("/") else "rel")
                schemes[k] = schemes.get(k, 0) + 1
            leaks = [s for s in srcs if LEAK.search(s)]
            app = [s for s in srcs if APP.search(s)]
            res = []
            for s in app[:12]:
                if re.match(r"^[a-z-]+:", s): res.append(f"{s} [scheme]"); continue
                q = os.path.normpath(os.path.join(os.path.dirname(p), sm.get("sourceRoot", "") or "", s))
                res.append(f"{s} [{'exists in bundle' if os.path.exists(q) else 'not in bundle'}]")
            print(f"{os.path.relpath(p, d)}: {os.path.getsize(p)} B, file={sm.get('file')}, sourceRoot={sm.get('sourceRoot')!r}, "
                  f"sources={len(srcs)} {schemes}, sourcesContent={sum(1 for c in content if c)}/{len(srcs)}, leaks={len(leaks)}")
            for s in leaks[:8]: print(f"   LEAK {s}")
            for s in res: print(f"   app {s}")
            print(f"   first {srcs[:4]}")
