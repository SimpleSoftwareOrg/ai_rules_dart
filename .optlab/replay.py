#!/usr/bin/env python3
"""Replays recorded Bazel worker requests (raw WorkRequest frames) into worker processes, without Bazel.

replay.py --worker=JSON --cwd=EXECROOT --frames=DIR [--tool NAME=FILE ...] MODE ...
  --worker: {"argv": [...]} of the recorded worker; --tool gives each variant the tool file that replaces argv[1].
Modes:
  pass  --rounds=N [--match=RE] [--every=K]   one warm process per variant, all frames once per round, variants in rotating order
  cold  --rounds=N --frame=RE                  a fresh process per sample: start to first answer
  pool  --sizes=1,2,4 --rounds=N               N processes share a queue of all frames, fresh processes each time
  loop  --match=RE --seconds=S --pidfile=F     warms up with all frames, writes its pid, repeats the matching frames (for perf)
  stay  --rounds=N                             one process, all frames N times: memory after each round
A request that does not answer with exit code 0 ends the program."""
import argparse, glob, json, math, os, re, statistics as st, subprocess, sys, threading, time, queue
p = argparse.ArgumentParser(); a = p.add_argument
a("--worker", required=True); a("--cwd", required=True); a("--frames", required=True); a("--tool", action="append", default=[])
a("mode"); a("--rounds", type=int, default=5); a("--match", default=""); a("--every", type=int, default=1); a("--frame", default="")
a("--sizes", default="1,2,4"); a("--seconds", type=float, default=8); a("--pidfile"); a("--out", default="optlab-out"); a("--name", default="replay")
a("--vm", action="append", default=[], help="VARIANT:flags of the VM, before the tool")
a("--extra", action="append", default=[], help="startup flag, or VARIANT:flag"); a("--warm", type=int, default=1)
o = p.parse_args(); TICK = os.sysconf("SC_CLK_TCK"); os.makedirs(o.out, exist_ok=True)
tools = dict(t.split("=", 1) for t in o.tool); base = json.load(open(o.worker))["argv"]

def varint(n):
    b = bytearray()
    while n > 127: b.append(n & 127 | 128); n >>= 7
    b.append(n); return bytes(b)

def args_of(frame):  # field 1, strings
    i = 0; out = []
    def v():
        nonlocal i; r = s = 0
        while True:
            c = frame[i]; i += 1; r |= (c & 127) << s; s += 7
            if c < 128: return r
    while i < len(frame):
        t = v()
        if t & 7 == 0: v(); continue
        n = v()
        if t >> 3 == 1: out.append(frame[i:i + n].decode())
        i += n
    return out

class Frame:
    def __init__(s, path):
        s.raw = open(path, "rb").read(); s.data = varint(len(s.raw)) + s.raw; s.args = args_of(s.raw)
        s.out = next((s.args[i + 1] for i, x in enumerate(s.args) if x == "--output" and i + 1 < len(s.args)), None) or next((x.split("=", 1)[1] for x in s.args if x.startswith("--output=")), "?")
        s.label = next((x.split("=", 1)[1] for x in s.args if x.startswith("--target-label=")), None) or next((s.args[i + 1] for i, x in enumerate(s.args[:-1]) if x == "--target-label"), "")
        s.name = (s.label or "") + " " + s.out

class Worker:
    n = 0
    def __init__(s, variant, log=None):
        argv = list(base)
        if variant in tools: argv[next(i for i, x in enumerate(argv) if x.endswith('.aot'))] = tools[variant]
        for x in o.vm:
            if x.split(":", 1)[0] == variant: argv[1:1] = x.split(":", 1)[1].split()
        argv += [e.split(":", 1)[1] if ":" in e else e for e in o.extra if ":" not in e or e.split(":", 1)[0] == variant]
        Worker.n += 1; s.logname = log or f"{o.out}/{o.name}-{variant}-{Worker.n}.log"; s.log = open(s.logname, "w")
        s.p = subprocess.Popen(argv, cwd=o.cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=s.log, bufsize=0)
    def ask(s, f):
        s.p.stdin.write(f.data); s.p.stdin.flush(); r = sh = 0
        while True:
            c = s.p.stdout.read(1)
            if not c: sys.exit(f"worker died on {f.name}; its log: " + open(s.logname).read()[-3000:])
            r |= (c[0] & 127) << sh; sh += 7
            if c[0] < 128: break
        b = b""
        while len(b) < r: b += s.p.stdout.read(r - len(b))
        if b[:1] == b"\x08": sys.exit(f"request {f.name} failed: " + b.decode(errors="replace")[:3000])
    def cpu(s):
        t = open(f"/proc/{s.p.pid}/stat").read().rsplit(")", 1)[1].split(); return (int(t[11]) + int(t[12])) / TICK
    def mem(s):
        t = open(f"/proc/{s.p.pid}/status").read(); return {k: int(re.search(k + r":\s+(\d+)", t)[1]) // 1024 for k in ("VmRSS", "VmHWM")}
    def close(s): s.p.stdin.close(); s.p.wait(); s.log.close()

frames = [Frame(x) for x in sorted(glob.glob(o.frames + "/*.bin"))]
if not frames: sys.exit("no frames in " + o.frames)
def pick(rx): return [f for f in frames if re.search(rx, f.name)]
def say(t):
    print(t, flush=True)
    if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
def sign(d):
    nz = [x for x in d if x]; m = len(nz)
    if not m: return 1.0
    e = max(sum(x < 0 for x in nz), sum(x > 0 for x in nz)); return min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m)
def table(title, S, unit="s"):
    say(f"### {title}\n\n| variant | median | IQR | difference per round | change | lower in | p |\n|---|---|---|---|---|---|---|"); first = next(iter(S)); m0 = st.median(S[first])
    for v, x in S.items():
        q = st.quantiles(x, n=4) if len(x) > 1 else [x[0]] * 3; d = [b - a for a, b in zip(S[first], x)]; md = st.median(d)
        say(f"| {v} | {st.median(x):.3f} {unit} | {q[2] - q[0]:.3f} | " + (" | | | |" if v == first else f"{md:+.3f} | {100 * md / (m0 or 1):+.1f}% | {sum(y < 0 for y in d)}/{len(d)} | {sign(d):.3f} |"))
    say(""); print("raw", title, json.dumps(S), flush=True); json.dump(S, open(f"{o.out}/{o.name}-{re.sub(r'[^A-Za-z0-9]+', '_', title)}.json", "w"))

names = list(tools) or ["recorded"]
if o.mode == "pass":
    fs = (pick(o.match) if o.match else frames)[::o.every]; W = {v: Worker(v) for v in names}
    for v in names:
        for _ in range(o.warm):
            for f in fs: W[v].ask(f)
    wall = {v: [] for v in names}; cpu = {v: [] for v in names}
    for r in range(o.rounds):
        k = r % len(names)
        for v in names[k:] + names[:k]:
            w = W[v]; c = w.cpu(); t = time.perf_counter()
            for f in fs: w.ask(f)
            wall[v].append(time.perf_counter() - t); cpu[v].append(w.cpu() - c)
    table(f"{o.name}: {len(fs)} requests, one warm worker, wall", wall); table(f"{o.name}: {len(fs)} requests, one warm worker, CPU", cpu)
    for v in names: say(f"{v}: {W[v].mem()}"); W[v].close()
elif o.mode == "cold":
    f = pick(o.frame)[0]; say(f"first request: {f.name}"); wall = {v: [] for v in names}; cpu = {v: [] for v in names}
    for r in range(o.rounds + 1):
        for v in (names if r % 2 else names[::-1]):
            t = time.perf_counter(); w = Worker(v, log=f"{o.out}/{o.name}-{v}.log"); w.ask(f); d = time.perf_counter() - t; c = w.cpu(); m = w.mem(); w.close()
            if r: wall[v].append(d); cpu[v].append(c)
        if r == o.rounds: say(f"memory after it: {m}")
    table(f"{o.name}: process start to first answer, wall", wall); table(f"{o.name}: process start to first answer, CPU", cpu)
elif o.mode == "pool":
    v = names[0]; sizes = [int(x) for x in o.sizes.split(",")]; R = {str(n): [] for n in sizes}; C = {str(n): [] for n in sizes}; M = {str(n): [] for n in sizes}
    fs = (pick(o.match) if o.match else frames)[::o.every]
    for r in range(o.rounds):
        for n in (sizes if r % 2 == 0 else sizes[::-1]):
            q = queue.SimpleQueue(); [q.put(f) for f in fs]; t = time.perf_counter(); W = [Worker(v, log=f"{o.out}/{o.name}-{n}-{i}.log") for i in range(n)]; bad = []
            def run(w):
                try:
                    while True: w.ask(q.get_nowait())
                except queue.Empty: pass
                except BaseException as e: bad.append(str(e))
            T = [threading.Thread(target=run, args=(w,)) for w in W]; [x.start() for x in T]; [x.join() for x in T]
            if bad: sys.exit(bad[0])
            R[str(n)].append(time.perf_counter() - t); C[str(n)].append(sum(w.cpu() for w in W)); M[str(n)].append(sum(w.mem()["VmRSS"] for w in W)); [w.close() for w in W]
    table(f"{o.name}: {len(fs)} requests from cold, by number of workers, wall", R); table(f"{o.name}: the same, CPU", C); table(f"{o.name}: the same, resident memory of all workers", M, "MB")
elif o.mode == "poolv":
    n = int(o.sizes); fs = (pick(o.match) if o.match else frames)[::o.every]; R = {v: [] for v in names}; C = {v: [] for v in names}; M = {v: [] for v in names}
    for r in range(o.rounds + 1):
        k = r % len(names)
        for v in names[k:] + names[:k]:
            q = queue.SimpleQueue(); [q.put(f) for f in fs]; t = time.perf_counter(); W = [Worker(v, log=f"{o.out}/{o.name}-{v}-{i}.log") for i in range(n)]; bad = []
            def run(w):
                try:
                    while True: w.ask(q.get_nowait())
                except queue.Empty: pass
                except BaseException as e: bad.append(str(e))
            T = [threading.Thread(target=run, args=(w,)) for w in W]; [x.start() for x in T]; [x.join() for x in T]
            if bad: sys.exit(bad[0])
            d = time.perf_counter() - t
            if r: R[v].append(d); C[v].append(sum(w.cpu() for w in W)); M[v].append(sum(w.mem()["VmRSS"] for w in W))
            [w.close() for w in W]
    table(f"{o.name}: {len(fs)} requests from cold, {n} workers, wall", R); table(f"{o.name}: the same, CPU", C); table(f"{o.name}: the same, resident memory", M, "MB")
elif o.mode == "loop":
    w = Worker(names[0]); fs = pick(o.match); fs = fs if o.match == "." else fs[:40]
    if not fs: sys.exit("nothing matches " + o.match)
    for f in frames: w.ask(f)
    for f in fs: w.ask(f)
    open(o.pidfile + ".tmp", "w").write(str(w.p.pid)); os.rename(o.pidfile + ".tmp", o.pidfile); time.sleep(1.5)
    c = w.cpu(); t = time.perf_counter(); n = 0
    while time.perf_counter() - t < o.seconds:
        for f in fs: w.ask(f); n += 1
    say(f"{o.match}: {len(fs)} frames, {n} requests, {1000 * (time.perf_counter() - t) / n:.2f} ms wall and {1000 * (w.cpu() - c) / n:.2f} ms CPU each, {sum(len(f.args) for f in fs) // len(fs)} arguments, {w.mem()}"); w.close()
elif o.mode == "stay":
    w = Worker(names[0]); say("| round | wall | CPU | VmRSS MB | VmHWM MB |\n|---|---|---|---|---|")
    for r in range(o.rounds):
        c = w.cpu(); t = time.perf_counter()
        for f in frames: w.ask(f)
        m = w.mem(); say(f"| {r} | {time.perf_counter() - t:.2f} s | {w.cpu() - c:.2f} s | {m['VmRSS']} | {m['VmHWM']} |")
    w.close()
