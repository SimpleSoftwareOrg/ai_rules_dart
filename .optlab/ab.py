#!/usr/bin/env python3
"""Paired A/B timing on one runner. Alternates the order (AB, BA, AB, ...), so drift hits both sides.

ab.py --name NAME --pairs N [--warmup K] [--prep-a CMD] [--prep-b CMD] --a CMD --b CMD
  --prep-*  untimed command before each timed run (reset state, apply an edit)
A failing command (timed or prep) aborts with exit 1: a broken run is never a data point.
Wall is always meaningful. CPU/RSS count only child processes of the command: NOT a Bazel server or its workers.
Writes a table to stdout and $GITHUB_STEP_SUMMARY, raw samples to optlab-out/NAME.json."""
import argparse, json, math, os, re, shutil, statistics as st, subprocess, sys, time
try:
    import resource
except ImportError:  # Windows: wall time only
    resource = None
BASH = os.environ.get("AB_BASH") or shutil.which("bash") or "bash"  # on Windows, not System32's WSL bash
p = argparse.ArgumentParser()
p.add_argument("--name", required=True); p.add_argument("--pairs", type=int, default=10); p.add_argument("--warmup", type=int, default=1)
for s in "ab": p.add_argument(f"--{s}", required=True); p.add_argument(f"--prep-{s}")
o = p.parse_args()
cmd = {"a": o.a, "b": o.b}; prep = {"a": o.prep_a, "b": o.prep_b}
def sh(c, what):
    r = subprocess.run([BASH, "-euo", "pipefail", "-c", c], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if r.returncode:
        sys.stdout.write(r.stdout.decode(errors="replace")[-8000:]); sys.exit(f"ab: {what} failed with {r.returncode}: {c}")
def one(s):
    if prep[s]: sh(prep[s], "prep-" + s)
    if resource is None:
        t = time.perf_counter(); sh(cmd[s], s); return time.perf_counter() - t, 0.0
    u0 = resource.getrusage(resource.RUSAGE_CHILDREN); t = time.perf_counter(); sh(cmd[s], s)
    w = time.perf_counter() - t; u1 = resource.getrusage(resource.RUSAGE_CHILDREN)
    return w, (u1.ru_utime + u1.ru_stime) - (u0.ru_utime + u0.ru_stime)
for _ in range(o.warmup): one("a"); one("b")
S = {"a": [], "b": []}
for i in range(o.pairs):
    for s in ("ab" if i % 2 == 0 else "ba"): S[s].append(one(s))
out = [f"### {o.name} ({o.pairs} alternating pairs, {o.warmup} warm-up)", "", "| metric | A median | B median | B-A median of pairs | change | A spread (IQR) | B faster in | sign test p |", "|---|---|---|---|---|---|---|---|"]
res = {}
for k, n in enumerate(("wall", "cpu (children)")):
    a = [x[k] for x in S["a"]]; b = [x[k] for x in S["b"]]; d = [y - x for x, y in zip(a, b)]
    nz = [x for x in d if x]; win = sum(x < 0 for x in d); m = len(nz); e = max(sum(x < 0 for x in nz), sum(x > 0 for x in nz))
    pv = min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m) if m else 1.0
    q = st.quantiles(a, n=4) if len(a) > 1 else [a[0]] * 3; ma, mb, md = st.median(a), st.median(b), st.median(d)
    out.append(f"| {n} | {ma:.4f} s | {mb:.4f} s | {md:+.4f} s | {100 * md / ma if ma else 0:+.1f}% | {q[2] - q[0]:.4f} s | {win}/{len(d)} | {pv:.3f} |")
    res[n] = {"a": a, "b": b, "median_delta": md, "p": pv}
txt = "\n".join(out + ["", f"A: `{o.a}`", "", f"B: `{o.b}`", ""]); print(txt)
if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(txt + "\n")
os.makedirs("optlab-out", exist_ok=True); json.dump(res, open("optlab-out/" + re.sub(r"[^A-Za-z0-9._-]+", "_", o.name) + ".json", "w"))
