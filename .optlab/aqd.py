#!/usr/bin/env python3
"""aqd.py AQUERY_TEXT: per mnemonic, the -D flags of its actions (aquery --output=text, --include_param_files)."""
import collections, re, sys
s = open(sys.argv[1]).read(); by = collections.defaultdict(set); n = collections.Counter()
for blk in re.split(r"\naction '", s):
    m = re.search(r"Mnemonic: (\S+)", blk)
    if not m: continue
    n[m[1]] += 1
    by[m[1]].update(re.findall(r"(?:-D|--define=)([A-Za-z_][A-Za-z0-9_.]*=[^ ,\"\]]*)", blk))
for k in sorted(by):
    if by[k]: print(f"  - {k} ({n[k]} actions): " + " ".join(sorted(by[k])))
print(f"  - actions without any -D: {sum(v for k, v in n.items() if not by[k])} of {sum(n.values())}")
