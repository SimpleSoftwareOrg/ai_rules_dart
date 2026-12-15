"""R8 of one app in a fresh JVM (what the first R8 request of a worker is): today's flags, C1 only (#800), and with a JDK AOT cache
(JEP 514/515) trained on ANOTHER app's R8 run, with and without C1. aotflags.py JAVA JAR ROUNDS; reads /tmp/train.tpl and
/tmp/target.tpl (R8 parameter files with @SIDE@ in the output paths)."""
import hashlib, os, resource, shutil, statistics as st, subprocess as sp, sys, time
java, jar, rounds = sys.argv[1], sys.argv[2], int(sys.argv[3])
tool = ["-XX:+UseParallelGC", "-Xss4m"]; aot = "/tmp/train.aot"; self_aot = "/tmp/self.aot"


def run(tpl, side, flags):
    d = f"/tmp/o/{side}"; shutil.rmtree(d, ignore_errors=True); os.makedirs(d); p = f"/tmp/{side}.params"
    open(p, "w").write(open(tpl).read().replace("@SIDE@", side))
    t = time.perf_counter(); c0 = resource.getrusage(resource.RUSAGE_CHILDREN)
    cwd = "/tmp/exec-train" if "train" in tpl else "/tmp/exec-target"
    r = sp.run(["/usr/bin/time", "-f", "%M", "-o", "/tmp/rss", java] + flags + ["-cp", jar, "rules_flutter.android.AndroidTool", "@" + p], capture_output=True, text=True, timeout=500, cwd=cwd)
    s = time.perf_counter() - t; c1 = resource.getrusage(resource.RUSAGE_CHILDREN)
    if r.returncode: raise RuntimeError((r.stdout + r.stderr)[-2000:])
    h = {}
    for root, _, fs in os.walk(d):
        for f in fs: h[os.path.relpath(os.path.join(root, f), d)] = hashlib.sha256(open(os.path.join(root, f), "rb").read()).hexdigest()
    return s, c1.ru_utime + c1.ru_stime - c0.ru_utime - c0.ru_stime, int(open("/tmp/rss").read().split()[-1]) / 1024, h, (r.stdout + r.stderr)


sides = {"A today (C2, ParallelGC)": tool, "C1 only (#800)": tool + ["-XX:TieredStopAtLevel=1"]}
try:
    t = time.perf_counter(); r = run("/tmp/train.tpl", "train", tool + ["-XX:AOTCacheOutput=" + aot])
    print(f"AOT cache trained on the OTHER app's R8: {os.path.getsize(aot)/1e6:.0f} MB, training run {r[0]:.1f} s (whole step {time.perf_counter()-t:.1f} s)", flush=True)
    sides["AOT cache (other app)"] = tool + ["-XX:AOTMode=on", "-XX:AOTCache=" + aot]
    sides["AOT cache (other app) + C1"] = tool + ["-XX:AOTMode=on", "-XX:AOTCache=" + aot, "-XX:TieredStopAtLevel=1"]
except Exception as e: print("AOT cache training failed:", str(e)[-1500:], flush=True)
try:
    r = run("/tmp/target.tpl", "selftrain", tool + ["-XX:AOTCacheOutput=" + self_aot])
    print(f"AOT cache trained on THIS app's R8 (bound, not realistic): {os.path.getsize(self_aot)/1e6:.0f} MB, training run {r[0]:.1f} s", flush=True)
    r = run("/tmp/target.tpl", "self", tool + ["-XX:AOTMode=on", "-XX:AOTCache=" + self_aot]); print(f"one run with it: {r[0]:.1f} s, CPU {r[1]:.0f} s", flush=True)
except Exception as e: print("self-trained cache failed:", str(e)[-800:], flush=True)
ids = list(sides); res = {k: [] for k in ids}; ref = None; diff = {k: set() for k in ids}; bad = 0
for i in range(rounds):
    order = ids[i % len(ids):] + ids[:i % len(ids)]
    for k in (order if i % 2 == 0 else order[::-1]):
        if res[k] is None: continue
        try: r = run("/tmp/target.tpl", str(ids.index(k)), sides[k])
        except Exception as e: print(f"{k} failed: {str(e)[-800:]}", flush=True); res[k] = None; bad = 1; continue
        res[k].append(r[:3]); print(f"  round {i} | {k} | {r[0]:.2f} s | CPU {r[1]:.1f} s | {r[2]:.0f} MB", flush=True)
        if ref is None: ref = r[3]
        diff[k] |= {f for f in ref if r[3].get(f) != ref[f]}
print(f"\n| R8 of the target app, a fresh JVM ({rounds} rounds, rotated) | median s | min..max | faster than A | CPU s | peak MB | outputs against the first run |\n|---|---|---|---|---|---|---|")
a = res[ids[0]] or []
for k in ids:
    if not res[k]: continue
    w = [x[0] for x in res[k]]
    print(f"| {k} | {st.median(w):.2f} | {min(w):.2f}..{max(w):.2f} | {sum(x[0] < y[0] for x, y in zip(res[k], a))}/{len(w)} | {st.median(x[1] for x in res[k]):.1f} | {st.median(x[2] for x in res[k]):.0f} | {'same' if not diff[k] else 'differ: ' + ', '.join(sorted(diff[k])[:5])} |", flush=True)
sys.exit(bad)
