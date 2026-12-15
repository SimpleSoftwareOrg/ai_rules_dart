#!/usr/bin/env python3
"""cmds.py TITLE SHIMLOG AQUERY.json: the compile commands of a stock `flutter build web` (from the shim log: seconds, tool,
argv) against the rules' (aquery jsonproto with param files): every command with paths cut to basenames, then per kind (cfe,
js, wasm) the flags only one side passes. Markdown to stdout."""
import json, re, sys
title, shim, aq = sys.argv[1:4]
def norm(t):
    m = re.match(r"^(-[^=]+=)(.*)$", t)
    if m: return m[1] + ("/".join(m[2].split("/")[-1:]) if "/" in m[2] else m[2])
    return t.split("/")[-1] if "/" in t else t
def kind(argv):
    j = " ".join(argv)
    if "--cfe-only" in j: return "cfe"
    if "dart2wasm" in j or "compile wasm" in j or " wasm " in j: return "wasm"
    if "dart2js" in j or "compile js" in j: return "js"
    if "font-subset" in j or "font_subset" in j: return "font-subset"
    if "const_finder" in j: return "const_finder"
    if "wasm-opt" in j: return "wasm-opt"
    return None
stock = []
for line in open(shim):
    p = line.rstrip("\n").split("\t", 2)
    if len(p) < 3: continue
    argv = [p[1]] + p[2].split(" ")
    k = kind(argv)
    if k: stock.append((k, float(p[0]), argv))
bz = []
d = json.load(open(aq))
for a in d.get("actions", []):
    argv = list(a.get("arguments", []))
    for pf in a.get("paramFiles", []): argv += pf.get("arguments", [])
    m = a.get("mnemonic"); k = {"FlutterDart2JSCFE": "cfe", "FlutterDart2JS": "js", "FlutterDart2Wasm": "wasm"}.get(m, m)
    bz.append((k, argv))
print(f"### {title}\n")
for side, rows in (("stock", [(k, f"{s:.2f} s", a) for k, s, a in stock]), ("bazel", [(k, "", a) for k, a in bz])):
    for k, s, a in rows:
        print(f"- {side} {k} {s}: `{' '.join(norm(t) for t in a)[:3000]}`")
print("\n| kind | flags only stock | flags only bazel |\n|---|---|---|")
for k in ("cfe", "js", "wasm"):
    fs = set(norm(t) for _, _, a in [x for x in stock if x[0] == k] for t in a if t.startswith("-"))
    fb = set(norm(t) for kk, a in bz if kk == k for t in a if t.startswith("-"))
    if fs or fb: print(f"| {k} | {' '.join(sorted(fs - fb)) or '-'} | {' '.join(sorted(fb - fs)) or '-'} |")
print()
