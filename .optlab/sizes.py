#!/usr/bin/env python3
"""sizes.py T: libapp.so (bytes, .text, .rodata, other sections), .symbols and obfuscation map of the rules and stock per variant
(default, sdi = split debug info, obf = obfuscate + split debug info). Markdown to stdout."""
import glob, gzip, os, subprocess, sys
T = sys.argv[1]
def sz(p): return os.path.getsize(p) if p and os.path.exists(p) else None
def gz(p): return len(gzip.compress(open(p, "rb").read(), 6)) if p and os.path.exists(p) else None
def sections(p):
    if not p or not os.path.exists(p): return {}
    out = subprocess.run(["size", "-A", p], capture_output=True, text=True).stdout
    return {l.split()[0]: int(l.split()[1]) for l in out.splitlines() if l.startswith(".")}
def f(n): return "-" if n is None else f"{n:,}"
rows = ["| variant | side | libapp.so B | gz | .text | .rodata | other sections | .symbols B | map B | bundle B |", "|---|---|---|---|---|---|---|---|---|---|"]
app = {"default": "app_flutter", "sdi": "app_flutter_sdi", "obf": "app_flutter_obf"}
for v in ("default", "sdi", "obf"):
    for side in ("stock", "bazel"):
        lib = f"{T}/out/{side}-{v}/lib/libapp.so"; s = sections(lib)
        if side == "bazel":
            sym = f"{T}/out/bazel-{v}.{app[v]}.symbols"; mp = f"{T}/out/bazel-{v}.{app[v]}.obfuscation_map.json"
        else:
            sym = (glob.glob(f"{T}/sym-{v}/*.symbols") or [None])[0]; mp = f"{T}/stock-obf-map.json" if v == "obf" else None
        bundle = sum(os.path.getsize(os.path.join(d, x)) for d, _, fs in os.walk(f"{T}/out/{side}-{v}") for x in fs)
        other = {k: n for k, n in s.items() if k not in (".text", ".rodata")}
        rows.append(f"| {v} | {side} | {f(sz(lib))} | {f(gz(lib))} | {f(s.get('.text'))} | {f(s.get('.rodata'))} | {' '.join(f'{k}={n}' for k, n in other.items())} | {f(sz(sym))} | {f(sz(mp))} | {bundle:,} |")
print("\n".join(rows))
