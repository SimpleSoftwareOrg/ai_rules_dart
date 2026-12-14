#!/usr/bin/env python3
"""actions.py TITLE A.txt B.txt: two `bazel aquery --output=text` of one workspace path, matched by mnemonic and outputs:
which actions are in one only, and which are in both with another key or text."""
import collections, difflib, re, sys
def read(path):
    out = {}
    for block in re.split(r"(?m)^(?=action ')", open(path).read()):
        if not block.startswith("action '"): continue
        m = re.search(r"^  Mnemonic: (.*)$", block, re.M); o = re.search(r"^  Outputs: (.*)$", block, re.M); c = re.search(r"^  Configuration: (.*)$", block, re.M)
        k = (m and m[1], o and o[1], c and c[1]); n = 0
        while (k, n) in out: n += 1
        out[(k, n)] = block.strip()
    return out
title, a, b = sys.argv[1], read(sys.argv[2]), read(sys.argv[3])
if not a or not b: sys.exit(f"{title}: no actions ({len(a)}, {len(b)})")
key = lambda s: (re.search(r"^  ActionKey: (.*)$", s, re.M) or [0, "-"])[1]
gone, new = [x for x in a if x not in b], [x for x in b if x not in a]; both = [x for x in a if x in b]
keys = [x for x in both if key(a[x]) != key(b[x])]; text = [x for x in both if a[x] != b[x] and key(a[x]) == key(b[x])]
print(f"{title}: {len(a)} against {len(b)} actions; {len(both) - len(keys) - len(text)} in both with the same key and text, {len(keys)} with another key, {len(text)} with the same key and another text, {len(gone)} only in A, {len(new)} only in B")
for what, d, l in (("only in A", a, gone), ("only in B", b, new)):
    for t, n in sorted(collections.Counter(d[x].split("\n")[0].rstrip(":") for x in l).items())[:30]: print(f"    {what}: {n} {t[:150]}")
for what, l in (("another key", keys), ("another text", text)):
    if l: print(f"    {what}: " + ", ".join(f"{n} {m}" for m, n in collections.Counter(x[0][0] for x in l).most_common(12)))
    for x in l[:2]: print("\n".join("      " + y[:220] for y in list(difflib.unified_diff(a[x].split("\n"), b[x].split("\n"), lineterm="", n=0))[2:12]))
