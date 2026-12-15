#!/usr/bin/env python3
"""bdiff.py A B: sizes, bytes that differ, and the first differences with their surroundings (printable), of two files or
two directories (each file of A against B's)."""
import os, sys
def show(a, b):
    x = open(a, "rb").read(); y = open(b, "rb").read()
    d = [i for i in range(min(len(x), len(y))) if x[i] != y[i]]
    print(f"{a}: {len(x)} vs {len(y)} bytes, {len(d)} differ in the common part" + ("" if d or len(x) != len(y) else " (SAME)"))
    shown = -1000
    for i in d[:400]:
        if i - shown < 120: continue
        shown = i; s = max(0, i - 40)
        f = lambda z: "".join(chr(c) if 32 <= c < 127 else "." for c in z[s:i + 60])
        print(f"  at {i}:\n    A {f(x)}\n    B {f(y)}")
        if shown > 0 and len([j for j in d if j <= i]) > 300: break
a, b = sys.argv[1:3]
if os.path.isdir(a):
    for r, _, fs in os.walk(a):
        for n in sorted(fs): p = os.path.join(r, n); show(p, os.path.join(b, os.path.relpath(p, a)))
else: show(a, b)
