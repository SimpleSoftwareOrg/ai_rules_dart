#!/usr/bin/env python3
"""fold.py IN OUT: `perf script -F comm,tid,ip,sym,dso` text into folded stacks, 'comm;root;...;leaf count'."""
import collections, re, sys
C = collections.Counter(); st = []; comm = None
def flush():
    if comm is not None and st: C[";".join([comm] + st[::-1])] += 1
for line in open(sys.argv[1], errors="replace"):
    line = line.rstrip("\n")
    if not line: flush(); comm = None; st = []; continue
    if not line[0].isspace() or comm is None: comm = re.sub(r"\s+\d+.*$", "", line.strip()); st = []; continue
    m = re.match(r"\s*([0-9a-f]+) (.*) \((.*)\)$", line)
    if not m: continue
    s = re.sub(r"\+0x[0-9a-f]+$", "", m[2]); st.append((s if s != "[unknown]" else "[" + m[3].split("/")[-1] + "]").replace(";", ","))
flush()
with open(sys.argv[2], "w") as f:
    for k, n in C.most_common(): f.write(f"{k} {n}\n")
print(sum(C.values()), "samples,", len(C), "stacks")
