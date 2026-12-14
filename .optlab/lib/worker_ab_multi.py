#!/usr/bin/env python3
"""Paired A/B of two AndroidTool deploy jars as persistent workers on the parameter file of a real action.
worker_ab.py --name N --pairs P --java JAVA --a A.jar --b B.jar --params FILE [--flag-b=ARG ...] [--max-ratio]
Run in the execution root. `--out` is redirected; after each run the output is compared by hash across A and B."""
import argparse, hashlib, json, math, os, statistics as st, subprocess, sys, time
p = argparse.ArgumentParser()
p.add_argument("--name", required=True); p.add_argument("--pairs", type=int, default=15); p.add_argument("--warmup", type=int, default=6)
p.add_argument("--java", required=True); p.add_argument("--a", required=True); p.add_argument("--b", required=True); p.add_argument("--params", required=True)
p.add_argument("--differ", action="store_true", help="outputs may differ")
o = p.parse_args()
flags = ["-Xshare:auto", "-XX:+UseParallelGC", "-Xss4m"]
src = open(o.params).read().splitlines(); W = {}; out = {}
for s, jar in (("a", o.a), ("b", o.b)):
    d = f"/tmp/wab/{o.name}/{s}"; os.makedirs(d, exist_ok=True)
    args = list(src); out[s] = []
    for i, x in enumerate(args):
        if x.startswith("--out"): args[i + 1] = f"{d}/{i}-{os.path.basename(args[i + 1])}"; out[s].append(args[i + 1])
    open(f"{d}/params", "w").write("\n".join(args) + "\n")
    W[s] = (subprocess.Popen([o.java, *flags, "-cp", jar, "rules_flutter.android.AndroidTool", "--persistent_worker"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True), f"{d}/params")
def one(s):
    for f in out[s]:
        if os.path.exists(f): os.remove(f)
    w, f = W[s]; t = time.perf_counter()
    w.stdin.write(json.dumps({"arguments": ["@" + f]}) + "\n"); w.stdin.flush(); r = json.loads(w.stdout.readline())
    t = time.perf_counter() - t
    if r["exitCode"]: sys.exit(f"{s} failed: {r['output'][-4000:]}")
    return t
h = lambda f: hashlib.sha256(open(f, "rb").read()).hexdigest()
for _ in range(o.warmup): one("a"); one("b")
S = {"a": [], "b": []}
for i in range(o.pairs):
    for s in ("ab" if i % 2 == 0 else "ba"): S[s].append(one(s))
diff = [os.path.basename(x) for x, y in zip(out["a"], out["b"]) if h(x) != h(y)]; same = not diff; size = sum(map(os.path.getsize, out["a"])), sum(map(os.path.getsize, out["b"]))
d = [b - a for a, b in zip(S["a"], S["b"])]; win = sum(x < 0 for x in d); n = len(d); e = max(win, n - win)
pv = min(1.0, 2 * sum(math.comb(n, j) for j in range(e, n + 1)) / 2 ** n); q = st.quantiles(S["a"], n=4); ma, mb, md = st.median(S["a"]), st.median(S["b"]), st.median(d)
print(f"| {o.name} | {size[0]/1e6:.1f} MB | {ma*1000:.1f} ms | {mb*1000:.1f} ms | {md*1000:+.1f} ms ({100*md/ma:+.0f}%) | {(q[2]-q[0])*1000:.1f} ms | {win}/{n} | {pv:.4f} | {'all %d identical' % len(out['a']) if same else 'DIFFER: ' + ', '.join(diff)} |")
os.makedirs(os.environ["GITHUB_WORKSPACE"] + "/optlab-out", exist_ok=True); json.dump(S, open(os.environ["GITHUB_WORKSPACE"] + f"/optlab-out/w-{o.name}.json", "w"))
for w, _ in W.values(): w.stdin.close(); w.wait()
if not same and not o.differ: sys.exit("outputs differ")
