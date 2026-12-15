#!/usr/bin/env python3
"""Life of the analyzer workers under Bazel (lane L2).

life.py sample OUT.tsv STOPFILE PHASEFILE [NAME=OUTPUT_BASE...]
    every 0.5 s: each analyzer_summary process: time, phase (the text of PHASEFILE, then /NAME of the output base its
    working directory is in), pid, mnemonic (from the worker log its stderr goes to), VmRSS, VmHWM (KB), CPU seconds.
life.py session WS ROUNDS PHASEFILE NAME
    a long session of edits in a generated workspace (gen_l1.py), one build of the lint per round; cycles leaf body edit,
    middle body edit, comment-only edit, API edit of the lowest layer. Prints and saves the wall of each round.
life.py report SAMPLES.tsv LOGDIR NAME
    per phase: processes per mnemonic, new processes, summed RSS at the end and its peak, CPU; per mnemonic from the
    --worker-timing lines: requests, ms, cold (first request of a process) against warm, replay/memo/session facts,
    store hits and misses, storeMb.
"""
import collections, glob, json, os, re, statistics as st, subprocess, sys, time

def sample(out, stop, phasefile, *roots):
    roots = [r.split("=", 1) for r in roots]; tck = os.sysconf("SC_CLK_TCK"); f = open(out, "w"); t0 = time.time()
    while not os.path.exists(stop):
        ph = open(phasefile).read().strip() if os.path.exists(phasefile) else "-"
        for p in filter(str.isdigit, os.listdir("/proc")):
            try:
                if b"analyzer_summary" not in open(f"/proc/{p}/cmdline", "rb").read(): continue
                if b"--persistent_worker" not in open(f"/proc/{p}/cmdline", "rb").read(): continue
                log = os.readlink(f"/proc/{p}/fd/2"); m = re.search(r"worker-\d+-(\w+)\.log", log); mn = m.group(1) if m else "?"
                s = open(f"/proc/{p}/status").read(); rss = int(re.search(r"VmRSS:\s+(\d+)", s).group(1)); hwm = int(re.search(r"VmHWM:\s+(\d+)", s).group(1))
                cwd = os.readlink(f"/proc/{p}/cwd"); tag = next((n for n, r in roots if cwd.startswith(r)), "")
                phx = ph + "/" + tag if tag else ph
                fl = open(f"/proc/{p}/stat").read().rsplit(")", 1)[1].split(); cpu = (int(fl[11]) + int(fl[12])) / tck
            except (OSError, AttributeError, IndexError, ValueError): continue
            f.write(f"{time.time() - t0:.1f}\t{phx}\t{p}\t{mn}\t{rss}\t{hwm}\t{cpu:.2f}\n")
        f.flush(); time.sleep(0.5)

def bz(ws, *a):
    r = subprocess.run(["bazel", "--host_jvm_args=-Xmx2500m", *a], cwd=ws, capture_output=True, text=True)
    if r.returncode: print(r.stderr[-3000:]); sys.exit(f"bazel {a[0]} failed")
    return r

def body_fn(k): return f"int optlab() {{\n  return {k};\n}}\n"  # as dart format writes it

def session(ws, rounds, phasefile, name):
    flags = os.environ.get("FLAGS", "").split()
    layers = len(glob.glob(f"{ws}/l*")); mid = layers // 2; walls = collections.defaultdict(list); rows = []
    kinds = os.environ.get("KINDS", "leaf-body mid-body mid-comment low-api").split()
    # prime: the functions the body edits change, added and built once untimed; else the first body edit of a file adds a
    # public function, an API edit (the ~400 actions of the first mid-body edit of runs 49457597462 and 49471730395)
    for f in {f"{ws}/l{layers - 1}/p{layers - 1}_0/lib/x.dart", f"{ws}/l{mid}/p{mid}_3/lib/x.dart"}:
        t0 = open(f).read().split("\n// optlab\n")[0]; open(f, "w").write(t0 + "\n// optlab\n" + body_fn(0))
    open(phasefile, "w").write("session-prime"); bz(ws, "build", "--noshow_progress", *flags, "//...")
    for i in range(rounds):
        k = kinds[i % len(kinds)]
        f = {"leaf-body": f"{ws}/l{layers - 1}/p{layers - 1}_0/lib/x.dart", "mid-body": f"{ws}/l{mid}/p{mid}_3/lib/x.dart",
             "mid-comment": f"{ws}/l{mid}/p{mid}_5/lib/x.dart", "low-api": f"{ws}/l0/p0_1/lib/x.dart", "mid-api": f"{ws}/l{mid}/p{mid}_7/lib/x.dart"}[k]
        t0 = open(f).read().split("\n// optlab\n")[0]
        add = {"leaf-body": body_fn(i + 1), "mid-body": body_fn(i + 1),
               "mid-comment": f"// comment {i}\n", "low-api": f"int optlab{i}() => 1;\n", "mid-api": f"int optlab{i}() => 1;\n"}[k]
        open(f, "w").write(t0 + "\n// optlab\n" + add); open(phasefile, "w").write(f"session-{i:03d}-{k}")
        t = time.perf_counter(); r = bz(ws, "build", "--noshow_progress", *flags, "//..."); w = time.perf_counter() - t
        pr = [l for l in r.stderr.splitlines() if "processes" in l]
        walls[k].append(w); rows.append((i, k, w)); print(i, k, f"{w:.2f}", pr[-1] if pr else "", flush=True)
    t = [f"### {name}: {rounds} edits in one server", "", "| edit | rounds | median s | first | last |", "|---|---|---|---|---|"]
    for k in kinds:
        if walls[k]: t.append(f"| {k} | {len(walls[k])} | {st.median(walls[k]):.2f} | {walls[k][0]:.2f} | {walls[k][-1]:.2f} |")
    print("\n".join(t)); open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write("\n".join(t) + "\n\n")
    json.dump(rows, open(os.path.join(os.environ.get("GITHUB_WORKSPACE", "."), "optlab-out", f"{name}.json"), "w"))

LINE = re.compile(r"analyzer_summary: timing \S+ total=(\d+)ms(.*)")
def report(samples, logdir, name):
    by = collections.defaultdict(list)
    for l in open(samples):
        t, ph, p, mn, rss, hwm, cpu = l.rstrip("\n").split("\t"); by[ph].append((float(t), int(p), mn, int(rss), int(hwm), float(cpu)))
    out = [f"### {name}: worker processes by phase", "", "| phase | processes by mnemonic | new | RSS sum at end MB | peak RSS sum MB | largest RSS MB | CPU s in phase |", "|---|---|---|---|---|---|---|"]
    seen = set(); cpu_last = {}
    phases = sorted(by, key=lambda ph: by[ph][0][0])
    for ph in phases:
        rows = by[ph]; pids = {}
        for _, p, mn, *_ in rows: pids[p] = mn
        new = [p for p in pids if p not in seen]; seen.update(pids)
        ts = sorted({r[0] for r in rows}); sums = collections.defaultdict(int)
        for r in rows: sums[r[0]] += r[3]
        last = ts[-1]; end = sum(r[3] for r in rows if r[0] == last)
        cpu = 0.0
        for p in pids:
            c = max(r[5] for r in rows if r[1] == p); cpu += c - cpu_last.get(p, 0.0); cpu_last[p] = c
        cnt = collections.Counter(pids.values())
        out.append(f"| {ph} | {', '.join(f'{m} {n}' for m, n in sorted(cnt.items()))} | {len(new)} | {end / 1024:.0f} | {max(sums.values()) / 1024:.0f} | {max(r[3] for r in rows) / 1024:.0f} | {cpu:.1f} |")
    # Worker timing lines
    req = collections.defaultdict(list)
    for log in sorted(glob.glob(f"{logdir}/**/worker-*.log", recursive=True)):
        m = re.search(r"worker-(\d+)-(\w+)\.log", log); mn = m.group(2); first = True
        for l in open(log, errors="replace"):
            g = LINE.search(l)
            if not g: continue
            facts = dict(re.findall(r"(\w+)=(\S+)", g.group(2)))
            req[mn].append((int(g.group(1)), first, facts, os.path.basename(log))); first = False
    out += ["", f"### {name}: requests by worker log (--worker-timing)", "", "| mnemonic | logs | requests | total s | first request of a log, median ms | others, median ms | replay hit/miss | memo hit/miss | session new/hit/other | store hits / misses / puts | storeMb max |", "|---|---|---|---|---|---|---|---|---|---|---|"]
    for mn, rs in sorted(req.items()):
        c = lambda k, v: sum(1 for r in rs if r[2].get(k) == v)
        so = sum(1 for r in rs if "session" in r[2] and r[2]["session"] not in ("new", "hit"))
        h = sum(int(r[2].get("hits", 0)) for r in rs); mi = sum(int(r[2].get("misses", 0)) for r in rs); pu = sum(int(r[2].get("puts", 0)) for r in rs)
        fst = [r[0] for r in rs if r[1]]; oth = [r[0] for r in rs if not r[1]]
        out.append(f"| {mn} | {len({r[3] for r in rs})} | {len(rs)} | {sum(r[0] for r in rs) / 1000:.1f} | {st.median(fst) if fst else 0:.0f} | {st.median(oth) if oth else 0:.0f} | {c('replay', 'hit')}/{c('replay', 'miss')} | {c('memo', 'hit')}/{c('memo', 'miss')} | {c('session', 'new')}/{c('session', 'hit')}/{so} | {h} / {mi} / {pu} | {max((int(r[2].get('storeMb', 0)) for r in rs), default=0)} |")
    # phase-level facts: the median of the main phases per mnemonic
    out += ["", "| mnemonic | phase | requests with it | summed s |", "|---|---|---|---|"]
    for mn, rs in sorted(req.items()):
        ph = collections.defaultdict(list)
        for r in rs:
            for k, v in r[2].items():
                if v.endswith("ms") and k != "total": ph[k].append(int(v[:-2]))
        for k, v in sorted(ph.items(), key=lambda x: -sum(x[1]))[:8]: out.append(f"| {mn} | {k} | {len(v)} | {sum(v) / 1000:.1f} |")
    t = "\n".join(out); print(t); open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write(t + "\n\n")

def pairs(samples, base, other, name):
    """Phases NAME-RR-ARM (flow.py with PHASE=...): per round the peak of the summed RSS of an arm's workers; pairs, sign test."""
    import math
    peak = collections.defaultdict(lambda: collections.defaultdict(int))
    for l in open(samples):
        t, ph, p, mn, rss, hwm, cpu = l.rstrip("\n").split("\t")
        m = re.match(rf"{re.escape(name)}-(\d+)-(\w+)(?:/(\w+))?$", ph)  # a worker of another arm's server (tag) is not this arm's
        if m and (m.group(3) is None or m.group(3).endswith(m.group(2))): peak[(int(m.group(1)), m.group(2))][t] += int(rss)
    rows = []
    for r in sorted({k[0] for k in peak}):
        a, b = peak.get((r, base)), peak.get((r, other))
        if a and b: rows.append((max(a.values()) / 1024, max(b.values()) / 1024))
    if not rows: print(f"{name}: no samples"); return
    d = [y - x for x, y in rows]; w = sum(v < 0 for v in d); K = len([v for v in d if v]); e = max(w, K - w)
    p = min(1, 2 * sum(math.comb(K, j) for j in range(e, K + 1)) / 2 ** K) if K else 1
    t = (f"### {name}: peak RSS sum of the workers per round, MB\n\n| round | {base} | {other} |\n|---|---|---|\n" + "".join(f"| {i} | {x:.0f} | {y:.0f} |\n" for i, (x, y) in enumerate(rows))
         + f"\nmedian {st.median(x for x, _ in rows):.0f} -> {st.median(y for _, y in rows):.0f} MB, median of pairs {st.median(d):+.0f} MB ({100 * st.median(d) / st.median(x for x, _ in rows):+.1f} %), lower in {w}/{len(d)}, sign test p {p:.3f}\n")
    print(t); open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write(t + "\n")

if __name__ == "__main__":
    c = sys.argv[1]
    if c == "sample": sample(*sys.argv[2:])
    elif c == "session": session(sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5])
    elif c == "report": report(*sys.argv[2:5])
    elif c == "pairs": pairs(*sys.argv[2:6])
    else: sys.exit("unknown command")
