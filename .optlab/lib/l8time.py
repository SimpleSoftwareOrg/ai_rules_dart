"""l8time.py JAVA JAR N: L8 of a shrinking release build (/tmp/l8.params, run in /tmp/exec-target) N times in ONE persistent worker,
as Bazel runs it on each release code edit; prints each request's time and the lab patch's split into its three steps."""
import json, os, re, shutil, statistics as st, subprocess as sp, sys, time
java, jar, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
args = [l.rstrip("\n") for l in open("/tmp/l8.params")]
w = sp.Popen([java, "-XX:+UseParallelGC", "-Xss4m", "-cp", jar, "rules_flutter.android.AndroidTool", "--persistent_worker"],
             stdin=sp.PIPE, stdout=sp.PIPE, text=True, cwd="/tmp/exec-target")
rows = []
for i in range(n):
    shutil.rmtree("/tmp/l8o", ignore_errors=True); os.makedirs("/tmp/l8o")
    t = time.perf_counter(); w.stdin.write(json.dumps({"arguments": args, "requestId": i}) + "\n"); w.stdin.flush()
    r = json.loads(w.stdout.readline()); s = time.perf_counter() - t
    if r["exitCode"]: print(r["output"][-3000:]); sys.exit(1)
    m = dict((k, int(v)) for k, v in re.findall(r"(\S+)=(\d+)", r["output"].split("lab-l8 ms:")[1].splitlines()[0]))
    rows.append((s, m)); print(f"request {i}: {s:.2f} s | {m}", flush=True)
w.stdin.close(); w.wait()
warm = rows[1:]
print(f"\n| L8 in a warm worker (requests 2..{n}) | median ms | min..max |\n|---|---|---|")
print(f"| whole request | {st.median(x[0] for x in warm)*1000:.0f} | {min(x[0] for x in warm)*1000:.0f}..{max(x[0] for x in warm)*1000:.0f} |")
for k in rows[0][1]:
    v = [x[1][k] for x in warm]; print(f"| {k} | {st.median(v):.0f} | {min(v)}..{max(v)} |")
print(f"first request (cold worker): {rows[0][0]:.2f} s {rows[0][1]}")
