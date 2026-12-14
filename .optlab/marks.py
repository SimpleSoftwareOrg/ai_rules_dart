#!/usr/bin/env python3
"""marks.py N CMD: runs CMD N times and prints the median end of each phase the runner marks, its length and its share."""
import re, statistics as st, subprocess, sys, time
n = int(sys.argv[1]); ends = {}; order = []; walls = []
for i in range(n + 1):
    t = time.time(); r = subprocess.run(sys.argv[2], shell=True, capture_output=True, text=True); w = time.time() - t
    if r.returncode: sys.exit(r.stdout + r.stderr)
    if not i: continue
    walls.append(w); last = 0
    for name, us in re.findall(r"^MARK (.+) (\d+)$", r.stderr, re.M):
        if name not in ends: ends[name] = []; order.append(name)
        ends[name].append((int(us) - last) / 1000); last = int(us)
total = st.median(walls) * 1000; print(f"| phase until | median ms | min | max | share |\n|---|---|---|---|---|")
for k in order: print(f"| {k} | {st.median(ends[k]):.1f} | {min(ends[k]):.1f} | {max(ends[k]):.1f} | {st.median(ends[k]) / total:.0%} |")
print(f"| whole process | {total:.1f} | {min(walls) * 1000:.1f} | {max(walls) * 1000:.1f} | |\n")
