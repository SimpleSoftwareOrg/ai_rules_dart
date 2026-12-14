#!/usr/bin/env python3
"""Several checkouts, rotated order: wall time of a build and the peak memory of the Android tool's JVMs.
multi.py NAME ROUNDS WARMUP PREP CMD  with {d} = the checkout's workspace; variants from $VARIANTS ("A=/path B=/path ...")."""
import json, math, os, statistics as st, subprocess, sys, threading, time
name, rounds, warm, prep, cmd = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5]
V = dict(x.split("=", 1) for x in os.environ["VARIANTS"].split()); S = {k: [] for k in V}
def sh(c, d):
    r = subprocess.run(["bash", "-euo", "pipefail", "-c", c], cwd=d, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode: sys.exit(r.stdout[-6000:] + f"\nfailed: {c} in {d}")
import hashlib
def base(d): return os.environ['RUNNER_TEMP'] + '/ob-' + hashlib.md5(d.encode()).hexdigest()[:8]
def jvms(ob):
    rss = []
    for p in filter(str.isdigit, os.listdir("/proc")):
        try:
            if b"rules_flutter.android.AndroidTool" in open(f"/proc/{p}/cmdline", "rb").read() and os.readlink(f"/proc/{p}/cwd").startswith(os.path.realpath(ob)):
                rss.append(int(next(l for l in open(f"/proc/{p}/smaps_rollup") if l.startswith("Pss:")).split()[1]))
        except (OSError, StopIteration): pass
    return len(rss), sum(rss) / 1024
def one(k):
    d = V[k]; sh(prep, d); stop = threading.Event(); peak = [0, 0.0]
    def watch():
        while not stop.wait(0.5):
            n, m = jvms(base(d)); peak[0] = max(peak[0], n); peak[1] = max(peak[1], m)
    w = threading.Thread(target=watch); w.start(); t = time.perf_counter(); sh(cmd, d); t = time.perf_counter() - t; stop.set(); w.join(); return t, peak[1], peak[0]
for _ in range(warm):
    for k in V: one(k)
keys = list(V)
for i in range(rounds):
    for k in keys[i % len(keys):] + keys[:i % len(keys)]: S[k].append(one(k))
out = [f"### {name} ({rounds} rounds, rotated order, {warm} warm-up)", "", "| variant | wall median | min..max | change of the pairs against A | faster in | p | peak memory (PSS) of the tool's JVMs, median | JVMs |", "|---|---|---|---|---|---|---|---|"]
a = [x[0] for x in S["A"]]
for k in keys:
    w = [x[0] for x in S[k]]; d = [y - x for x, y in zip(a, w)]; win = sum(x < 0 for x in d); n = len(d); e = max(win, n - win)
    p = min(1.0, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n)
    c = "" if k == "A" else f"{st.median(d):+.2f} s ({100 * st.median(d) / st.median(a):+.0f}%)"
    out.append(f"| {k} | {st.median(w):.2f} s | {min(w):.2f}..{max(w):.2f} | {c} | {'' if k == 'A' else f'{win}/{n}'} | {'' if k == 'A' else f'{p:.3f}'} | {st.median(x[1] for x in S[k]):.0f} MB | {max(x[2] for x in S[k])} |")
t = "\n".join(out) + "\n"; print(t); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
o = os.environ["GITHUB_WORKSPACE"] + "/optlab-out"; os.makedirs(o, exist_ok=True); json.dump(S, open(f"{o}/{name.replace(' ', '_').replace('/', '_')}.json", "w"))
