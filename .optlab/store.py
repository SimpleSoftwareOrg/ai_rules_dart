#!/usr/bin/env python3
"""The analyzer workers' store budget against time and memory (L3, part 2).

store.py toggle NAME ROUNDS EDIT ARM=WS...
    one long session per arm (its own Bazel server; the budget is in the workspace's .bazelrc), alternating arms per round:
    EDIT toggles between two public APIs (state A in even rounds, B in odd ones), as a switch between two branches does,
    then a lint build without a disk cache, so a request whose inputs recur reaches the worker and its store.
    Per round: wall, worker request time, store hits / misses / puts summed over the round's requests, the largest store
    (storeMb) and the RSS sum of the arm's workers after the round; table of pairs against the first arm.
"""
import glob, json, math, os, re, statistics as st, subprocess, sys, time

OUT = os.path.join(os.environ.get("GITHUB_WORKSPACE", "."), "optlab-out")
ASPECT = ["--aspects=@rules_dart//dart:analyze.bzl%dart_analyze", "--output_groups=+dart_analyze", "--noshow_progress"]

def emit(t):
    print(t, flush=True)
    if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")

def bz(ws, *a):
    r = subprocess.run(["bazel", "--host_jvm_args=-Xmx3g", *a], cwd=ws, capture_output=True, text=True)
    if r.returncode: print(r.stderr[-5000:]); sys.exit(f"bazel {a[0]} failed in {ws}")
    return r

def workers(ob):
    res = []
    for d in glob.glob("/proc/[0-9]*"):
        try:
            if "--persistent_worker" in open(d + "/cmdline").read() and os.readlink(d + "/cwd").startswith(ob):
                res.append(int(re.search(r"VmRSS:\s+(\d+)", open(d + "/status").read())[1]) / 1024)
        except (OSError, TypeError): pass
    return res

def toggle(name, rounds, edit, *arms):
    arms = [a.split("=", 1) for a in arms]; ob = {}; pos = {}; S = {a: [] for a, _ in arms}; last = {}
    for a, ws in arms:
        ob[a] = os.path.realpath(bz(ws, "info", "output_base").stdout.strip())
        for f in glob.glob(f"{ob[a]}/bazel-workers/worker-*.log"): pos[f] = os.path.getsize(f)  # earlier builds' lines are not ours
    def state(ws, k):
        f = f"{ws}/{edit}"; t0 = open(f).read().split("\n// optlab\n")[0]
        tag = str(k) if os.environ.get("UNIQUE") else "AB"[k % 2]  # UNIQUE: a new API every round, the store only grows
        open(f, "w").write(t0 + "\n// optlab\n" + f"int optlab{tag}() => {k % 2};\n")
    for i in range(rounds):
        for a, ws in (arms if i % 2 == 0 else arms[::-1]):
            logs = glob.glob(f"{ob[a]}/bazel-workers/worker-*.log")
            state(ws, i); t = time.perf_counter(); bz(ws, "build", *ASPECT, "//..."); wall = time.perf_counter() - t
            m = {"wall": wall, "worker_s": 0.0, "requests": 0, "hits": 0, "misses": 0, "puts": 0}
            store = {}
            for f in glob.glob(f"{ob[a]}/bazel-workers/worker-*.log"):
                h = open(f, errors="replace"); h.seek(pos.get(f, 0)); txt = h.read(); pos[f] = h.tell()
                for l in txt.splitlines():
                    if ": timing " not in l: continue
                    m["requests"] += 1; m["worker_s"] += int(re.search(r"total=(\d+)ms", l)[1]) / 1000
                    for k in ("hits", "misses", "puts"):
                        g = re.search(rf" {k}=(\d+)", l); m[k] += int(g[1]) if g else 0
                    g = re.search(r" storeMb=(\d+)", l)
                    if g: store[f] = int(g[1])
                last.setdefault(a, {}).update(store)
            w = workers(ob[a]); m["store_max_mb"] = max(last[a].values() or [0]); m["store_sum_mb"] = sum(last[a].values())
            m["rss_sum_mb"] = sum(w); m["workers"] = len(w)
            S[a].append(m); print(i, a, {k: round(v, 2) for k, v in m.items()}, flush=True)
    base = arms[0][0]; skip = int(os.environ.get("SKIP", "2"))  # the first rounds fill the store in every arm
    rows = [f"### {name}: {rounds} alternating rounds of a toggled API edit ({edit}); pairs from round {skip}", "",
            f"| arm | metric | median | against {base} (median of pairs) | change | IQR of {base} | lower in | sign test p |", "|---|---|---|---|---|---|---|---|"]
    for a, _ in arms:
        for k in S[base][0]:
            x = [m[k] for m in S[base][skip:]]; y = [m[k] for m in S[a][skip:]]
            if a == base: rows.append(f"| {a} | {k} | {st.median(x):.2f} | | | | | |"); continue
            d = [v - u for u, v in zip(x, y)]; nz = [v for v in d if v]; K = len(nz); w = sum(v < 0 for v in d); e = max(w, K - w)
            p = min(1, 2 * sum(math.comb(K, j) for j in range(e, K + 1)) / 2 ** K) if K else 1; q = st.quantiles(x, n=4) if len(x) > 1 else [x[0]] * 3
            rows.append(f"| {a} | {k} | {st.median(y):.2f} | {st.median(d):+.2f} | {100 * st.median(d) / (st.median(x) or 1):+.1f}% | {q[2] - q[0]:.2f} | {w}/{len(d)} | {p:.3f} |")
    emit("\n".join(rows) + "\n"); json.dump(S, open(f"{OUT}/{name}.json", "w"))

if __name__ == "__main__":
    if sys.argv[1] == "toggle": toggle(sys.argv[2], int(sys.argv[3]), sys.argv[4], *sys.argv[5:])
    else: sys.exit(__doc__)
