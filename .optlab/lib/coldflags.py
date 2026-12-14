"""One-shot runs of AndroidTool actions with different JVM flags, rotated order. coldflags.py JAVA JAR; reads /tmp/<action>.tpl."""
import hashlib, os, resource, shutil, statistics as st, subprocess as sp, sys, time
java, jar = sys.argv[1:3]; tool = ["-Xshare:auto", "-XX:+UseParallelGC", "-Xss4m"]; once = ["-Xshare:auto", "-XX:TieredStopAtLevel=1", "-XX:+UseSerialGC"]; aot = "/tmp/tool.aot"
plan = {"r8": (4, {"A tool (today)": tool, "C1 only": tool + ["-XX:TieredStopAtLevel=1"], "G1": ["-Xshare:auto", "-XX:+UseG1GC", "-Xss4m"], "heap 8 GB": tool + ["-Xmx8g"], "AOT cache": tool + ["-XX:AOTCache=" + aot]}),
        "l8": (7, {"A tool_once (today)": once, "tool": tool, "AOT cache": tool + ["-XX:AOTCache=" + aot]}),
        "bundle": (7, {"A tool_once (today)": once, "tool": tool, "AOT cache": tool + ["-XX:AOTCache=" + aot]})}
def run(action, side, flags):
    d = f"/tmp/o/{side}/{action}"; shutil.rmtree(d, ignore_errors=True); os.makedirs(d); p = f"/tmp/{action}-{side}.params"; open(p, "w").write(open(f"/tmp/{action}.tpl").read().replace("@SIDE@", side))
    t = time.perf_counter(); c0 = resource.getrusage(resource.RUSAGE_CHILDREN)
    r = sp.run(["/usr/bin/time", "-f", "%M", "-o", "/tmp/rss", java] + flags + ["-cp", jar, "rules_flutter.android.AndroidTool", "@" + p], capture_output=True, text=True, timeout=400); s = time.perf_counter() - t; c1 = resource.getrusage(resource.RUSAGE_CHILDREN)
    if r.returncode: raise RuntimeError((r.stdout + r.stderr)[-1500:])
    h = {}
    for root, _, fs in os.walk(d):
        for f in fs: h[os.path.relpath(os.path.join(root, f), d)] = hashlib.sha256(open(os.path.join(root, f), "rb").read()).hexdigest()
    return s, c1.ru_utime + c1.ru_stime - c0.ru_utime - c0.ru_stime, int(open("/tmp/rss").read().split()[-1]) / 1024, h
try:
    t = time.perf_counter(); run("r8", "train", tool + ["-XX:AOTCacheOutput=" + aot]); print(f"AOT cache: {os.path.getsize(aot)/1e6:.0f} MB, made by one R8 run in {time.perf_counter()-t:.0f} s", flush=True)
except Exception as e: print("AOT cache failed:", str(e)[:900], flush=True)
bad = 0
for action, (rounds, sides) in plan.items():
    if not os.path.exists(f"/tmp/{action}.tpl"): continue
    if not os.path.exists(aot): sides.pop("AOT cache")
    ids = list(sides); res = {k: [] for k in ids}; ref = None; diff = {k: set() for k in ids}
    for i in range(rounds):
        order = ids[i % len(ids):] + ids[:i % len(ids)]
        for k in (order if i % 2 == 0 else order[::-1]):
            if res[k] is None: continue
            try: r = run(action, str(ids.index(k)), sides[k])
            except Exception as e: print(f"{action}, {k} failed: {str(e)[:600]}", flush=True); res[k] = None; bad = 1; continue
            res[k].append(r[:3]); print(f"  {action} | {k} | {r[0]:.2f} s", file=sys.stderr, flush=True)
            if ref is None: ref = r[3]
            diff[k] |= {f for f in ref if r[3].get(f) != ref[f]}
    print(f"\n| {action}, a fresh JVM ({rounds} rounds) | median s | min..max | faster than today | CPU s | peak MB | outputs |\n|---|---|---|---|---|---|---|")
    a = res[ids[0]]
    for k in ids:
        if not res[k]: continue
        w = [x[0] for x in res[k]]; print(f"| {k} | {st.median(w):.2f} | {min(w):.2f}..{max(w):.2f} | {sum(x[0] < y[0] for x, y in zip(res[k], a))}/{len(w)} | {st.median(x[1] for x in res[k]):.1f} | {st.median(x[2] for x in res[k]):.0f} | {'same' if not diff[k] else 'differ: ' + ', '.join(sorted(diff[k])[:4])} |", flush=True)
sys.exit(bad)
