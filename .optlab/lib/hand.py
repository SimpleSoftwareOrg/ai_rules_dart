#!/usr/bin/env python3
"""Where flutter_dev's handover goes: launch `fd.sh run ... --machine` N times under `strace -f -e execve,exit_group`
(and N times without strace), each until app.started, then app.stop. Per launch: the time of every process that
started before the stock tool, with its run time, and the time flutter_dev printed the stock command (the handover).

usage: hand.py <outdir> <n> <workdir> <argv json>
"""
import collections, json, os, re, statistics as st, subprocess as sp, sys, threading, time

out, n, wd, argv = sys.argv[1], int(sys.argv[2]), sys.argv[3], json.loads(sys.argv[4])


def launch(trace):
    cmd = (["strace", "-f", "-tt", "-e", "trace=execve,exit_group", "-qq", "-o", trace] if trace else []) + argv
    t0 = time.time(); marks = {}; lines = []
    p = sp.Popen(cmd, cwd=wd, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE, text=True, bufsize=1, start_new_session=True)
    done = threading.Event(); app = {}

    def err():
        for l in p.stderr:
            lines.append((time.time() - t0, "! " + l.rstrip()))
            if l.startswith("flutter_dev: ") and "--machine" in l: marks.setdefault("handover", time.time() - t0)
    threading.Thread(target=err, daemon=True).start()

    def outp():
        for l in p.stdout:
            l = l.strip(); lines.append((time.time() - t0, "> " + l[:300]))
            if not (l.startswith("[{") and l.endswith("}]")): continue
            for e in json.loads(l):
                ev = e.get("event")
                if ev and ev not in marks: marks[ev] = time.time() - t0
                if ev == "app.start": app["id"] = e["params"]["appId"]
                if ev == "app.started": done.set()
    threading.Thread(target=outp, daemon=True).start()
    ok = done.wait(300)
    try:
        if app.get("id"): p.stdin.write(json.dumps([{"id": 9, "method": "app.stop", "params": {"appId": app["id"]}}]) + "\n"); p.stdin.flush()
        p.wait(30)
    except Exception: pass
    try: os.killpg(p.pid, 9)
    except ProcessLookupError: pass
    time.sleep(1.0)
    return ok, t0, marks, lines


def timeline(trace, t0):
    start, end, what = {}, {}, {}
    for l in open(trace):
        m = re.match(r"(\d+)\s+(\d+):(\d+):(\d+\.\d+) (.*)", l)
        if not m: continue
        pid, h, mi, s, rest = m.groups(); t = int(h) * 3600 + int(mi) * 60 + float(s)
        if rest.startswith("execve(") and "= -1 " not in rest:
            a = re.findall(r'"([^"]*)"', rest)
            start.setdefault(pid, t); what[pid] = " ".join([os.path.basename(a[0])] + a[1:12])[:260] if a else rest[:80]
        elif rest.startswith("exit_group(") or rest.startswith("+++ exited"):
            end.setdefault(pid, t)
    lt = time.localtime(t0); day0 = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1))
    base = t0 - day0
    return sorted((start[p] - base, (end[p] - start[p]) if p in end else None, what[p]) for p in start)


res = collections.defaultdict(list)
for i in range(n):
    ok, t0, marks, lines = launch(None)
    res["plain handover"].append(marks.get("handover", -1)); res["plain app.started"].append(marks.get("app.started", -1))
    print(f"plain {i}: ok={ok} handover {marks.get('handover', -1):.2f} s, app.started {marks.get('app.started', -1):.2f} s", flush=True)
for i in range(n):
    tr = f"{out}/strace-{i}.txt"
    ok, t0, marks, lines = launch(tr)
    h = marks.get("handover", -1)
    print(f"\n### traced {i}: ok={ok} handover {h:.2f} s, app.started {marks.get('app.started', -1):.2f} s", flush=True)
    for s, d, w in timeline(tr, t0):
        if s > h + 0.3: break
        if any(x in w for x in ("uname", "sed ", "dirname", "basename", "readlink", "cat ", "grep ")) and (d or 0) < 0.02: continue
        print(f"  {s:6.3f} {'%6.3f' % d if d is not None else '   ?  '}  {w}", flush=True)
    for t, l in lines:
        if t <= h + 0.05 and l.startswith("!"): print(f"  {t:6.3f} {l[:160]}")
for k, v in res.items():
    v = [x for x in v if x >= 0]
    if v: print(f"{k}: median {st.median(v):.3f} s ({min(v):.3f}..{max(v):.3f}, n={len(v)})")
