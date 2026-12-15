#!/usr/bin/env python3
"""Sums the --worker-timing phases of every worker log of an output base, by mnemonic (lane L2).

wphases.py OUTPUT_BASE TITLE DIVISOR: seconds per phase over all `: timing` lines, divided by DIVISOR (rounds)."""
import collections, glob, os, re, sys
ob, title, div = sys.argv[1], sys.argv[2], float(sys.argv[3])
ph = collections.defaultdict(collections.Counter); n = collections.Counter()
for f in glob.glob(os.path.join(ob, "bazel-workers", "*.log")):
    m = re.search(r"worker-\d+-(\w+)\.log", f); mn = m.group(1) if m else "?"
    for l in open(f, errors="replace"):
        if ": timing " not in l: continue
        n[mn] += 1
        for k, v in re.findall(r"(\w+)=(\d+)ms", l): ph[mn][k] += int(v) / 1000
rows = [f"### {title}: worker phases, seconds per round (all timing lines / {div:g})", ""]
for mn in sorted(ph):
    rows.append(f"- {mn}: {n[mn]} timing lines in all, {n[mn] / div:.0f} per round; " + ", ".join(f"{k} {v / div:.2f}" for k, v in ph[mn].most_common()))
t = "\n".join(rows) + "\n"; print(t)
if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
