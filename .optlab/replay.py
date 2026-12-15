#!/usr/bin/env python3
"""Replays the analyzer_summary worker requests of a Bazel build against several builds of the tool.

capture: reads `bazel aquery --output=jsonproto --include_param_files` and the execroot, writes a request list.
run:     paired, alternating: one fresh worker per arm and round answers every request in order.
The outputs of a request go under <execroot>/_optlab/<arm>, so every arm reads the same inputs.
"""
import argparse, hashlib, json, math, os, re, shutil, statistics as st, subprocess, sys, time
from collections import defaultdict

trees = set()
def load_aquery(path):
    d = json.load(open(path))
    frag = {f["id"]: f for f in d.get("pathFragments", [])}
    memo = {}
    def frag_path(i):
        if i in memo: return memo[i]
        f = frag[i]; p = frag_path(f["parentId"]) + "/" + f["label"] if f.get("parentId") else f["label"]
        memo[i] = p; return p
    art = {a["id"]: frag_path(a["pathFragmentId"]) for a in d.get("artifacts", [])}
    trees.update(art[a["id"]] for a in d.get("artifacts", []) if a.get("isTreeArtifact"))
    sets = {s["id"]: s for s in d.get("depSetOfFiles", [])}
    def expand(ids):
        seen, out, stack, have = set(), [], list(ids), set()
        while stack:
            i = stack.pop()
            if i in seen: continue
            seen.add(i); s = sets[i]
            for a in s.get("directArtifactIds", []):
                if a not in have: have.add(a); out.append(art[a])
            stack.extend(s.get("transitiveDepSetIds", []))
        return out
    return d, art, expand

def capture(o):
    d, art, expand = load_aquery(o.aquery)
    reqs, digests = [], {}
    def digest(p):
        if p not in digests:
            f = os.path.join(o.execroot, p)
            digests[p] = hashlib.sha256(open(f, "rb").read()).hexdigest() if os.path.isfile(f) else None
        return digests[p]
    stats = defaultdict(lambda: [0, 0, 0])
    for a in d["actions"]:
        if not re.fullmatch(o.mnemonics, a["mnemonic"]): continue
        outs = [art[i] for i in a["outputIds"]]
        # aquery spells the whole command out, flag file included: the tool is the last program file before its arguments
        # (`paramFiles` holds parameter files of other actions, such as the layout manifest).
        argv = a["arguments"]; at = next((i for i, x in enumerate(argv[:8]) if re.search(r"\.(aot|dill|snapshot|jit)$", x)), None)
        if at is None: print("no tool in", argv[:6]); continue
        args = argv[at + 1:]
        if args[-1:] and args[-1].startswith("@"): sys.exit(f"aquery left a flag file in {a['mnemonic']}: {args[-1]}")
        inputs = expand(a.get("inputDepSetIds", []))
        full = []
        for p in sorted(set(inputs)):
            f = os.path.join(o.execroot, p)
            if os.path.isdir(f): full += [os.path.relpath(os.path.join(dp, x), o.execroot) for dp, _, fs in os.walk(f) for x in fs]
            else: full.append(p)
        ins = [(p, digest(p)) for p in full]
        ins = [(p, h) for p, h in ins if h]
        s = stats[a["mnemonic"]]; s[0] += 1; s[1] += len(ins); s[2] += sum(len(x) + 1 for x in args)
        reqs.append({"mnemonic": a["mnemonic"], "args": args, "outs": outs, "trees": [x for x in outs if x in trees], "inputs": ins,
                     "launch": argv[:at + 1],
                     "env": {e["key"]: e.get("value", "") for e in a.get("environmentVariables", [])}})
    order = {"DartAnalyzerSummary": 0, "DartAnalyzerSummaryBig": 0}
    reqs.sort(key=lambda r: (order.get(r["mnemonic"], 1), sum(x == "--summary" for x in r["args"]), r["outs"][0]))
    json.dump(reqs, open(o.out, "w"))
    for k, (n, i, b) in sorted(stats.items()):
        print(f"{k}: {n} requests, {i / n:.0f} inputs each, {b / n / 1024:.1f} KB of arguments each")
    if reqs: print("launch:", reqs[0]["launch"])
    kinds = defaultdict(lambda: [0, 0])
    for r in reqs:
        for p, _ in r["inputs"]:
            k = kinds[re.sub(r"[^/]+$", "*" + os.path.splitext(p)[1], p) if "dart_sdk" in p or "toolchain" in p else os.path.splitext(p)[1]]
            k[0] += 1; k[1] += os.path.getsize(os.path.join(o.execroot, p))
    for k, (n, b) in sorted(kinds.items(), key=lambda x: -x[1][0])[:40]: print(f"  {n / len(reqs):8.1f} per request {b / len(reqs) / 1e6:9.2f} MB  {k}")

def varint(n):
    b = bytearray()
    while True:
        b.append((n & 127) | (128 if n > 127 else 0)); n >>= 7
        if not n: return bytes(b)
def field(num, data): return varint(num << 3 | 2) + varint(len(data)) + data
def read_varint(f):
    n = s = 0
    while True:
        c = f.read(1)
        if not c: raise EOFError
        n |= (c[0] & 127) << s; s += 7
        if c[0] < 128: return n
def parse_response(b):
    i, code, out = 0, 0, ""
    def v():
        nonlocal i
        n = s = 0
        while True:
            c = b[i]; i += 1; n |= (c & 127) << s; s += 7
            if c < 128: return n
    while i < len(b):
        t = v()
        if t & 7 == 0:
            x = v()
            if t >> 3 == 1: code = x
        else:
            l = v()
            if t >> 3 == 2: out = b[i:i + l].decode(errors="replace")
            i += l
    return code, out

def own_packages(args):
    """The arguments with a --package-record only for the packages an --own-root names."""
    own = {v.split("\t")[0] for k, v in zip(args, args[1:]) if k == "--own-root"}; out = []; i = 0
    while i < len(args):
        if args[i] == "--package-record" and own and args[i + 1].split("\t")[0] not in own: i += 2; continue
        out.append(args[i]); i += 1
    return out

def frames(reqs, arm, drop, own=False):
    """The request bytes of one arm, its outputs moved under _optlab/<arm>; `drop` leaves matching inputs out."""
    res = []
    for r in reqs:
        outs = sorted(r["outs"], key=len, reverse=True)
        def move(x):
            for p in outs:
                at = x.find(p)
                if at >= 0: return x[:at] + f"_optlab/{arm}/" + x[at:]
            return x
        msg = b"".join(field(1, move(a).encode()) for a in (own_packages(r["args"]) if own else r["args"]))
        msg += b"".join(field(2, field(1, p.encode()) + field(2, h.encode())) for p, h in r["inputs"] if not (drop and re.search(drop, p)))
        res.append(varint(len(msg)) + msg)
    return res

def one(arm, cmd, fr, reqs, execroot, log, prefix=None):
    root = f"{execroot}/_optlab/{arm}"
    shutil.rmtree(root, ignore_errors=True)
    for r in reqs:
        for p in r["outs"]: os.makedirs(f"{root}/{p}" if p in r["trees"] else os.path.dirname(f"{root}/{p}"), exist_ok=True)
    env = dict(reqs[0]["env"]); env.setdefault("HOME", "/tmp"); env.setdefault("PATH", "/usr/bin:/bin")
    if os.name == "nt":  # what a Windows process needs to start, and the temp dir Bazel gives its workers
        for k in ("SYSTEMROOT", "WINDIR", "TMP", "TEMP", "USERPROFILE", "LOCALAPPDATA", "PATH"): env[k] = os.environ.get(k, env.get(k, ""))
    err = open(log, "w")
    t00 = time.perf_counter()
    w = subprocess.Popen((prefix or []) + cmd + ["--persistent_worker"], cwd=execroot, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err, env=env)
    per, codes = [], []
    for f in fr:
        t = time.perf_counter(); w.stdin.write(f); w.stdin.flush()
        n = read_varint(w.stdout); code, out = parse_response(w.stdout.read(n))
        per.append(time.perf_counter() - t); codes.append((code, out))
    wall = time.perf_counter() - t00
    cpu, hwm = usage(w)
    return {"wall": wall, "cpu": cpu, "rss_mb": hwm, "per": per, "codes": codes}

def usage(w):
    """CPU seconds and peak RSS (MB) of worker w, which then ends: /proc on Linux, wait4 on macOS, the Win32 API on Windows."""
    if os.path.exists(f"/proc/{w.pid}/stat"):
        stat = open(f"/proc/{w.pid}/stat").read().rsplit(")", 1)[1].split()
        cpu = (int(stat[11]) + int(stat[12])) / os.sysconf("SC_CLK_TCK")
        hwm = int(re.search(r"VmHWM:\s+(\d+)", open(f"/proc/{w.pid}/status").read()).group(1)) / 1024
        w.stdin.close(); w.wait(); return cpu, hwm
    if os.name == "nt":
        import ctypes
        from ctypes import wintypes as wt
        class PMC(ctypes.Structure):
            _fields_ = [("cb", wt.DWORD), ("PageFaultCount", wt.DWORD)] + [(n, ctypes.c_size_t) for n in (
                "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage", "QuotaPagedPoolUsage",
                "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage", "PagefileUsage", "PeakPagefileUsage")]
        h = wt.HANDLE(int(w._handle)); k32 = ctypes.WinDLL("kernel32"); m = PMC(); m.cb = ctypes.sizeof(m)
        k32.K32GetProcessMemoryInfo(h, ctypes.byref(m), m.cb)
        ft = [wt.FILETIME() for _ in range(4)]; k32.GetProcessTimes(h, *[ctypes.byref(x) for x in ft])
        cpu = sum((x.dwHighDateTime << 32 | x.dwLowDateTime) for x in ft[2:]) / 1e7
        w.stdin.close(); w.wait(); return cpu, m.PeakWorkingSetSize / 2**20
    w.stdin.close(); _, status, ru = os.wait4(w.pid, 0); w.returncode = status
    return ru.ru_utime + ru.ru_stime, ru.ru_maxrss / (2**20 if sys.platform == "darwin" else 1024)

def tree(root):
    res = {}
    for dp, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(dp, f); res[os.path.relpath(p, root)] = hashlib.sha256(open(p, "rb").read()).hexdigest()
    return res

def phases(log, reqs):
    """Sum of every phase of --worker-timing, by mnemonic."""
    by = defaultdict(lambda: defaultdict(float)); lines = [l for l in open(log, errors="replace") if ": timing " in l]
    for l, r in zip(lines, reqs):
        for k, v in re.findall(r"(\w+)=(\d+)ms", l): by[r["mnemonic"]][k] += int(v) / 1000
    return by

def armflags(o, n, kind="armflag"):
    """The --armflag NAME=FLAG (tool) or --armvm NAME=FLAG (VM, before the snapshot) values of arm NAME."""
    return [f.split("=", 1)[1] for f in getattr(o, kind) if f.split("=", 1)[0] == n]

def emit(txt):
    print(txt, flush=True)
    if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(txt + "\n")

def run(o):
    reqs = json.load(open(o.requests)); o.runtime = o.runtime or reqs[0]["launch"][0]; execroot = o.execroot
    if o.mnemonics: reqs = [r for r in reqs if re.fullmatch(o.mnemonics, r["mnemonic"])]
    if o.limit: reqs = reqs[: o.limit]
    if o.last: reqs = reqs[-o.last:]  # the requests with the most dependency summaries
    if o.again: reqs = reqs + [dict(r, mnemonic=r["mnemonic"] + "-again") for r in reqs] * o.again
    arms = [a.split("=", 1) for a in o.arm]; names = [a for a, _ in arms]
    drop = dict(x.split("=", 1) for x in o.drop)
    cmd = {}
    for n, tool in arms:
        rt, _, t = tool.rpartition("::")
        cmd[n] = [os.path.join(execroot, rt or o.runtime)] + armflags(o, n, "armvm") + [t] + o.flag + armflags(o, n)
    fr = {n: frames(reqs, n, drop.get(n), n in o.own) for n in names}
    S = {n: [] for n in names}; os.makedirs("optlab-out", exist_ok=True)
    T0 = time.perf_counter()
    for i in range(o.rounds + o.warmup):
        if o.budget and time.perf_counter() - T0 > o.budget: print('time budget used up'); break
        for n in (names if i % 2 == 0 else names[::-1]):
            x = one(n, cmd[n], fr[n], reqs, execroot, f"optlab-out/{o.name}.{n}.log")
            if i >= o.warmup: S[n].append(x)
    base = names[0]; ref = tree(f"{execroot}/_optlab/{base}")
    rows = [f"### {o.name}: {len(reqs)} requests, one worker, {len(S[base])} alternating rounds ({o.warmup} warm-up)", "",
            "| arm | metric | median | against " + base + " (median of pairs) | change | spread of " + base + " (IQR) | faster in | sign test p |", "|---|---|---|---|---|---|---|---|"]
    mn = sorted({r["mnemonic"] for r in reqs})
    def metric(x, m):
        if m in x: return x[m]
        return sum(p for p, r in zip(x["per"], reqs) if r["mnemonic"] == m)
    for n in names:
        for m in ["wall", "cpu", "rss_mb"] + mn:
            a = [metric(x, m) for x in S[base]]; b = [metric(x, m) for x in S[n]]
            if n == base: rows.append(f"| {n} | {m} | {st.median(a):.3f} | | | | | |"); continue
            d = [y - x for x, y in zip(a, b)]; win = sum(v < 0 for v in d); nz = [v for v in d if v]; k = len(nz)
            e = max(win, k - win); pv = min(1, 2 * sum(math.comb(k, j) for j in range(e, k + 1)) / 2 ** k) if k else 1
            q = st.quantiles(a, n=4) if len(a) > 1 else [a[0]] * 3
            rows.append(f"| {n} | {m} | {st.median(b):.3f} | {st.median(d):+.3f} | {100 * st.median(d) / (st.median(a) or 1):+.1f}% | {q[2] - q[0]:.3f} | {win}/{len(d)} | {pv:.3f} |")
    rows.append("")
    for n in names:
        bad = sum(c != 0 for c, _ in S[n][-1]["codes"])
        t = tree(f"{execroot}/_optlab/{n}"); diff = [p for p in set(ref) | set(t) if ref.get(p) != t.get(p)]
        prn = sum(a[1].replace(f"_optlab/{base}", "") != b[1].replace(f"_optlab/{n}", "") or a[0] != b[0] for a, b in zip(S[base][-1]["codes"], S[n][-1]["codes"]))
        rows.append(f"- {n}: {len(t)} output files, {len(diff)} differ from {base} {sorted(diff)[:5]}; {bad} requests failed; {prn} responses differ")
        if n == base and bad: rows.append("```\n" + next(x for c, x in S[n][-1]["codes"] if c)[:1500] + "\n```")
    ph = {n: phases(f"optlab-out/{o.name}.{n}.log", reqs) for n in names}
    for m in mn:
        keys = []
        for n in names:
            for k in ph[n][m]:
                if k not in keys: keys.append(k)
        if keys:
            rows += ["", f"Phases of {m} in the last round, seconds over all its requests:", "", "| arm | " + " | ".join(keys) + " |", "|---" * (len(keys) + 1) + "|"]
            for n in names: rows.append(f"| {n} | " + " | ".join(f"{ph[n][m].get(k, 0):.2f}" for k in keys) + " |")
    emit("\n".join(rows) + "\n")
    if all(c != 0 for c, _ in S[base][-1]["codes"]): sys.exit("every request failed: nothing was measured")
    json.dump({n: [{k: v for k, v in x.items() if k != "codes"} for x in S[n]] for n in names}, open(f"optlab-out/{o.name}.json", "w"))

def perf(o):
    """Records one worker run with perf and prints the hottest symbols."""
    reqs = json.load(open(o.requests)); o.runtime = o.runtime or reqs[0]["launch"][0]
    if o.mnemonics: reqs = [r for r in reqs if re.fullmatch(o.mnemonics, r["mnemonic"])]
    if o.last: reqs = reqs[-o.last:]
    n, tool = o.arm[0].split("=", 1)
    out = os.path.abspath(f"optlab-out/{o.name}.perf")
    cmd = [os.path.join(o.execroot, o.runtime)] + armflags(o, n, "armvm") + [tool] + o.flag + armflags(o, n)
    one(n, cmd, frames(reqs, n, None), reqs, o.execroot, f"optlab-out/{o.name}.log", prefix=["perf", "record", "-F", "999", "-g", "-o", out, "--"])
    for title, extra in (("dso", ["--no-children", "--sort", "dso"]), ("self", ["--no-children", "--sort", "symbol"]), ("inclusive", ["--children", "--sort", "symbol"])):
        r = subprocess.run(["perf", "report", "-i", out, "--stdio", "-g", "none", "--percent-limit", "0.3"] + extra, capture_output=True, text=True)
        open(f"optlab-out/{o.name}.{title}.txt", "w").write(r.stdout + r.stderr)
        emit(f"<details><summary>{o.name}: perf, {title}</summary>\n\n```\n" + "\n".join(l[:170] for l in r.stdout.splitlines() if l.strip() and not l.startswith("#"))[:9000] + "\n```\n</details>\n")
    os.remove(out)

def trace(o):
    """Counts the system calls of one worker run (strace -c -f) and prints the table."""
    reqs = json.load(open(o.requests)); o.runtime = o.runtime or reqs[0]["launch"][0]
    if o.mnemonics: reqs = [r for r in reqs if re.fullmatch(o.mnemonics, r["mnemonic"])]
    if o.last: reqs = reqs[-o.last:]
    n, tool = o.arm[0].split("=", 1)
    out = os.path.abspath(f"optlab-out/{o.name}.strace")
    cmd = [os.path.join(o.execroot, o.runtime)] + armflags(o, n, "armvm") + [tool] + o.flag + armflags(o, n)
    x = one(n, cmd, frames(reqs, n, None), reqs, o.execroot, f"optlab-out/{o.name}.log", prefix=["strace", "-f", "-c", "-o", out])
    emit(f"<details><summary>{o.name}: strace -c, {len(reqs)} requests, wall {x['wall']:.1f} s</summary>\n\n```\n" + open(out).read()[:6000] + "\n```\n</details>\n")

p = argparse.ArgumentParser(); sub = p.add_subparsers(dest="mode", required=True)
c = sub.add_parser("capture"); c.add_argument("--aquery", required=True); c.add_argument("--execroot", required=True); c.add_argument("--out", required=True)
c.add_argument("--mnemonics", default="DartAnalyze(Big)?|DartAnalyzerSummary(Big)?")
for nm in ("run", "perf", "trace"):
    r = sub.add_parser(nm); r.add_argument("--name", required=True); r.add_argument("--requests", required=True); r.add_argument("--execroot", required=True)
    r.add_argument("--runtime"); r.add_argument("--arm", action="append", required=True); r.add_argument("--flag", action="append", default=[])
    r.add_argument("--drop", action="append", default=[]); r.add_argument("--rounds", type=int, default=5); r.add_argument("--warmup", type=int, default=1)
    r.add_argument("--mnemonics"); r.add_argument("--budget", type=float, default=0); r.add_argument("--again", type=int, default=0); r.add_argument("--limit", type=int, default=0); r.add_argument("--last", type=int, default=0); r.add_argument("--own", action="append", default=[])
    r.add_argument("--armflag", action="append", default=[]); r.add_argument("--armvm", action="append", default=[])
o = p.parse_args(); {"capture": capture, "run": run, "perf": perf, "trace": trace}[o.mode](o)
