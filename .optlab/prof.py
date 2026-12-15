#!/usr/bin/env python3
"""prof.py NAME BASE_ARM ARM=PROFILE[,PROFILE...]...: where the time of the same build goes in each arm, from Bazel's JSON traces.

Per arm, over its traces: wall (first to last event), the build phases (between phase markers), and the summed duration of every
event category + name (labels, paths and numbers folded, so one row is one kind of work). Prints medians per trace, and the rows whose
difference to BASE_ARM is largest, so a regression shows where it sits."""
import collections, gzip, json, os, re, statistics as st, sys

FOLD = re.compile(r"(//|@)\S+|bazel-out/\S+|/\S+|\d+")

def events(path):
    with (gzip.open(path, "rt") if path.endswith(".gz") else open(path)) as f:
        d = json.load(f)
    return d["traceEvents"] if isinstance(d, dict) else d

def one(path):
    ev = [e for e in events(path) if e.get("ph") in ("X", "i", "I", "R") and "ts" in e]
    rows = collections.Counter()
    marks = sorted((e["ts"], e.get("name", "")) for e in ev if e.get("cat") == "build phase marker")
    t0 = min(e["ts"] for e in ev); t1 = max(e["ts"] + e.get("dur", 0) for e in ev)
    for e in ev:
        if e.get("ph") != "X": continue
        name = (e.get("args") or {}).get("mnemonic") or FOLD.sub("#", e.get("name", ""))[:70]
        rows[(e.get("cat", ""), name)] += e.get("dur", 0) / 1000
        rows[(e.get("cat", ""), "(count) " + name)] += 1
    phases = {}
    for (a, n), (b, _) in zip(marks, marks[1:] + [(t1, "")]):
        phases[n] = (b - a) / 1000
    return (t1 - t0) / 1000, phases, rows

name, base = sys.argv[1], sys.argv[2]
arms = {}
for spec in sys.argv[3:]:
    arm, files = spec.split("=", 1)
    arms[arm] = [one(f) for f in files.split(",") if os.path.exists(f)]
out = [f"#### {name}: medians per build, in ms", ""]
out.append("| arm | builds | wall | " + " | ".join(sorted({p for a in arms.values() for _, ph, _ in a for p in ph})) + " |")
phs = sorted({p for a in arms.values() for _, ph, _ in a for p in ph})
out.append("|---" * (3 + len(phs)) + "|")
for arm, a in arms.items():
    if not a: out.append(f"| {arm} | 0 |"); continue
    out.append(f"| {arm} | {len(a)} | {st.median(w for w, _, _ in a):.0f} | " + " | ".join(f"{st.median(ph.get(p, 0) for _, ph, _ in a):.0f}" for p in phs) + " |")
med = {arm: {k: st.median(r.get(k, 0) for _, _, r in a) for k in set().union(*(r.keys() for _, _, r in a))} for arm, a in arms.items() if a}
if base in med:
    for arm in med:
        if arm == base: continue
        keys = set(med[arm]) | set(med[base])
        d = sorted(keys, key=lambda k: -abs(med[arm].get(k, 0) - med[base].get(k, 0)))[:18]
        out += ["", f"{arm} against {base}: largest differences (summed ms, or counts)", "", "| category | name | " + base + " | " + arm + " | difference |", "|---|---|---|---|---|"]
        for k in d:
            out.append(f"| {k[0]} | {k[1]} | {med[base].get(k, 0):.1f} | {med[arm].get(k, 0):.1f} | {med[arm].get(k, 0) - med[base].get(k, 0):+.1f} |")
print("\n".join(out))
open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write("\n".join(out) + "\n\n")
