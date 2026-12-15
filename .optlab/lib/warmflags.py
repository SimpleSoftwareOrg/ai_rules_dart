"""R8 in a persistent worker: the first request and the ones after it, with the worker's JVM flags today (C2) and C1 only. warmflags.py JAVA JAR."""
import json, statistics as st, subprocess as sp, sys, time
java, jar = sys.argv[1:3]; tool = ["-Xshare:auto", "-XX:+UseParallelGC", "-Xss4m"]
sides = {"A today (C2)": tool, "B C1 only": tool + ["-XX:TieredStopAtLevel=1"]}; n = 5; res = {k: [] for k in sides}
open("/tmp/r8-w.params", "w").write(open("/tmp/r8.tpl").read().replace("@SIDE@", "w")); sp.run(["mkdir", "-p", "/tmp/o/w/r8"])
for block in (list(sides), list(sides)[::-1], list(sides), list(sides)[::-1]):
    for k in block:
        p = sp.Popen([java] + sides[k] + ["-cp", jar, "rules_flutter.android.AndroidTool", "--persistent_worker"], stdin=sp.PIPE, stdout=sp.PIPE, text=True); t = []
        for i in range(n):
            s = time.perf_counter(); p.stdin.write(json.dumps({"arguments": ["@/tmp/r8-w.params"]}) + "\n"); p.stdin.flush(); r = json.loads(p.stdout.readline()); t.append(time.perf_counter() - s)
            if r["exitCode"]: print(k, "failed", r["output"][-800:]); sys.exit(1)
        p.stdin.close(); p.wait(); res[k].append(t); print(k, " ".join(f"{x:.1f}" for x in t), flush=True)
print("\n| R8 in a worker (4 JVMs each, 5 requests per JVM) | 1st request, median | 2nd | 3rd to 5th, median | min..max of 3rd-5th |\n|---|---|---|---|---|")
for k, v in res.items():
    late = [x for r in v for x in r[2:]]; print(f"| {k} | {st.median(r[0] for r in v):.1f} s | {st.median(r[1] for r in v):.1f} s | {st.median(late):.1f} s | {min(late):.1f}..{max(late):.1f} |")
