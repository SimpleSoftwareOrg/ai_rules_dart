#!/usr/bin/env python3
"""Where the cost of a cold lint grows with the square of the library count.

scale.py run NAME WS CACHE   one clean lint of WS (tools from a fresh copy of CACHE): wall, phases, critical path, CPU of the
                             Bazel server / its sandboxed children / the persistent workers, peak RSS of the workers, every
                             --worker-timing line (subject = output, inputs, summaries), then an aquery of the analysis actions:
                             inputs, --summary and --package-record counts and argument bytes per action, by layer.
scale.py table               the runs side by side, per-request cost against the closure (least squares), phases by slope.
Everything lands in $OUT/scale/NAME.*; the summary goes to the step summary too."""
import glob, gzip, json, os, re, statistics as st, subprocess, sys, threading, time
from collections import defaultdict

OUT = os.path.join(os.environ.get("GITHUB_WORKSPACE", "."), "optlab-out", "scale"); os.makedirs(OUT, exist_ok=True)
X = ["--aspects=@rules_dart//dart:analyze.bzl%dart_analyze", "--output_groups=" + os.environ.get("GROUPS_", "+dart_analyze")]
MN = ["DartAnalyzerSummary", "DartAnalyze", "DartAnalyzerSummaryBig", "DartAnalyzeBig"]
T = [f"--worker_extra_flag={m}=--worker-timing" for m in MN] + os.environ.get("EXTRA", "").split()
CLK = os.sysconf("SC_CLK_TCK")

def emit(t):
    print(t, flush=True)
    if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")

def bz(ws, *a, check=True, out=None):
    r = subprocess.run(["bazel", "--host_jvm_args=-Xmx3g", *a], cwd=ws, capture_output=True, text=True)
    if out: open(out, "w").write(r.stdout if a[0] == "aquery" else r.stderr)
    if check and r.returncode:
        print(r.stderr[-6000:]); sys.exit(f"bazel {a[0]} failed in {ws} ({r.returncode})")
    return r

def stat(pid):
    try:
        s = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
        return [int(s[i]) / CLK for i in (11, 12, 13, 14)]
    except OSError: return None

def rss_hwm(pid):
    try:
        t = open(f"/proc/{pid}/status").read()
        return int(re.search(r"VmRSS:\s+(\d+)", t)[1]) / 1024, int(re.search(r"VmHWM:\s+(\d+)", t)[1]) / 1024
    except (OSError, TypeError): return 0, 0

def workers(ob):
    res = []
    for d in glob.glob("/proc/[0-9]*"):
        try:
            if "--persistent_worker" in open(d + "/cmdline").read() and os.readlink(d + "/cwd").startswith(ob): res.append(int(d[6:]))
        except OSError: pass
    return res

class Sampler(threading.Thread):
    def __init__(self, ob):
        super().__init__(daemon=True); self.ob = ob; self.stop = False; self.peak = 0; self.seen = {}
    def run(self):
        while not self.stop:
            tot = 0
            for p in workers(self.ob):
                r, h = rss_hwm(p); tot += r; self.seen[p] = max(self.seen.get(p, 0), h)
            self.peak = max(self.peak, tot); time.sleep(0.5)

def timing_lines(ob, sizes):
    res = []
    for f in glob.glob(f"{ob}/bazel-workers/worker-*.log"):
        mn = re.search(r"worker-\d+-(\w+)\.log", f)[1]; h = open(f, errors="replace"); h.seek(sizes.get(f, 0))
        res += [(mn, l.strip()) for l in h if ": timing " in l]
    return res

def layer(path):
    m = re.search(r"(?:^|/)l(\d+)/", path or ""); return int(m[1]) if m else -1

def phases(ev, ph, end):
    """analysis and execution seconds from the phase markers. Bazel 9 (Skymeld) has one merged phase, "Load, analyze
    dependencies and build artifacts": analysis is then the time from its start to the first action, execution the rest."""
    r = {}
    first = min((e["ts"] / 1e6 for e in ev if e.get("cat") == "action processing" and "ts" in e), default=None)
    for (a, x), (_, y) in zip(ph, ph[1:] + [("end", end)]):
        if a.startswith("Load and analyze"): r["analysis"] = y - x
        if a.startswith(("Prepare", "Build artifacts")): r["execution"] = r.get("execution", 0) + y - x
        if a.startswith("Load, analyze"):
            cut = min(max(first if first is not None else y, x), y)
            r["analysis"] = cut - x; r["execution"] = r.get("execution", 0) + y - cut
    return r

def profile(prof):
    ev = json.load(gzip.open(prof))["traceEvents"]; r = {"by_mnemonic": {}, "cats": {}, "critical": [0, 0.0]}
    ph = [(e["name"], e["ts"] / 1e6) for e in ev if e.get("cat") == "build phase marker"]
    end = max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e) / 1e6
    r.update(phases(ev, ph, end))
    bym = defaultdict(lambda: [0, 0.0]); cats = defaultdict(lambda: [0, 0.0])
    for e in ev:
        if e.get("ph") != "X": continue
        d = e.get("dur", 0) / 1e6; c = e.get("cat", "?")
        if c == "action processing":
            m = bym[e.get("args", {}).get("mnemonic", "?")]; m[0] += 1; m[1] += d
        if c == "critical path component": r["critical"][0] += 1; r["critical"][1] += d
        k = c + " / " + re.sub(r"[\d/@'\"].*$", "", e.get("name", "?"))[:40].strip(); cats[k][0] += 1; cats[k][1] += d
    r["by_mnemonic"] = dict(bym); r["cats"] = dict(sorted(cats.items(), key=lambda x: -x[1][1])[:40])
    return r

def aquery_stats(path):
    d = json.load(open(path))
    frag = {f["id"]: f for f in d.get("pathFragments", [])}; memo = {}
    def fp(i):
        if i in memo: return memo[i]
        f = frag[i]; p = fp(f["parentId"]) + "/" + f["label"] if f.get("parentId") else f["label"]; memo[i] = p; return p
    art = {a["id"]: fp(a["pathFragmentId"]) for a in d.get("artifacts", [])}
    sets = {s["id"]: s for s in d.get("depSetOfFiles", [])}; cnt = {}
    def count(ids):
        seen, have, stack = set(), set(), list(ids)
        while stack:
            i = stack.pop()
            if i in seen: continue
            seen.add(i); s = sets[i]; have.update(s.get("directArtifactIds", [])); stack.extend(s.get("transitiveDepSetIds", []))
        return have
    rows = []
    for a in d["actions"]:
        if a["mnemonic"] not in MN: continue
        ins = count(a.get("inputDepSetIds", [])); argv = a.get("arguments", [])
        sdk = sum(1 for i in ins if re.search(r"dart_(linux|macos)", art[i]))
        outs = [art[i] for i in a["outputIds"]]
        rows.append({"mn": a["mnemonic"], "layer": max(layer(o) for o in outs), "inputs": len(ins), "sdk": sdk,
                     "summaries": sum(x == "--summary" for x in argv), "records": sum(x == "--package-record" for x in argv),
                     "argbytes": sum(len(x) + 1 for x in argv)})
    return rows

def run(name, ws, cache):
    subprocess.run(["rm", "-rf", ws + ".run"], check=True); subprocess.run(["cp", "-r", cache, ws + ".run"], check=True)
    flags = [f"--disk_cache={ws}.run", *X, *T, "--noshow_progress"]
    bz(ws, "build", "--nobuild", *flags, "//...", out=f"{OUT}/{name}.nobuild.txt")  # fetch, load, analyze once
    bz(ws, "clean")
    ob = os.path.realpath(bz(ws, "info", "output_base").stdout.strip()); spid = int(bz(ws, "info", "server_pid").stdout.strip())
    sizes = {f: os.path.getsize(f) for f in glob.glob(f"{ob}/bazel-workers/worker-*.log")}
    s0 = stat(spid); smp = Sampler(ob); smp.start()
    prof = f"{OUT}/{name}.prof.gz"; t = time.perf_counter()
    r = bz(ws, "build", *flags, f"--profile={prof}", "//...", out=f"{OUT}/{name}.build.txt"); wall = time.perf_counter() - t
    smp.stop = True; smp.join(); s1 = stat(spid)
    wcpu = sum(sum((stat(p) or [0, 0])[:2]) for p in workers(ob))
    m = {"name": name, "wall": wall, "server_cpu": s1[0] + s1[1] - s0[0] - s0[1], "children_cpu": s1[2] + s1[3] - s0[2] - s0[3],
         "workers_cpu": wcpu, "workers": len(smp.seen), "workers_rss_peak_mb": smp.peak, "workers_hwm_max_mb": max(smp.seen.values() or [0]),
         "server_rss_mb": rss_hwm(spid)[1]}
    pl = [l for l in r.stderr.splitlines() if re.search(r"\d process", l)]; m["processes"] = pl[-1] if pl else ""
    m["profile"] = profile(prof)
    tl = timing_lines(ob, sizes); open(f"{OUT}/{name}.timing.tsv", "w").write("".join(f"{a}\t{b}\n" for a, b in tl))
    m["requests"] = len(tl)
    aq = os.path.join(os.environ.get("RUNNER_TEMP", "/tmp"), f"aq-{name}.json")
    bz(ws, "aquery", *flags, "--include_param_files", "--output=jsonproto", "//...", out=aq)
    rows = aquery_stats(aq); json.dump(rows, open(f"{OUT}/{name}.actions.json", "w"))
    m["actions"] = len(rows); m["sum_inputs"] = sum(x["inputs"] for x in rows); m["sum_argbytes"] = sum(x["argbytes"] for x in rows)
    json.dump(m, open(f"{OUT}/{name}.json", "w"), indent=1)
    open(f"{OUT}/{name}.execroot", "w").write(bz(ws, "info", "execution_root").stdout.strip())
    p = m["profile"]
    emit(f"- {name}: wall {wall:.1f} s (analysis {p.get('analysis', 0):.1f}, execution {p.get('execution', 0):.1f}, critical path {p['critical'][1]:.1f} s in {p['critical'][0]}), "
         f"CPU server {m['server_cpu']:.1f} / sandboxed {m['children_cpu']:.1f} / workers {wcpu:.1f} s, {len(tl)} timed requests, workers {m['workers']} peak RSS sum {smp.peak:.0f} MB; "
         f"{len(rows)} analysis actions, {m['sum_inputs']} inputs in all ({m['sum_inputs'] / max(1, len(rows)):.0f} each), {m['sum_argbytes'] / 1e6:.1f} MB of arguments; {m['processes']}")

def parse_line(mn, l):
    subj = re.search(r": timing (\S+)", l)[1]
    ph = {k: int(v) for k, v in re.findall(r" (\w+)=(\d+)ms", l)}
    f = {k: v for k, v in re.findall(r" (\w+)=([^\s=]+)(?= |$)", l) if not v.endswith("ms")}
    return {"mn": mn, "subject": subj, "layer": layer(subj), "total": ph.pop("total", 0), "phases": ph,
            "summaries": int(f.get("summaries", -1)), "inputs": int(f.get("inputs", -1))}

def fit(xs, ys):
    n = len(xs)
    if n < 3: return 0, 0
    mx, my = st.mean(xs), st.mean(ys); vx = sum((x - mx) ** 2 for x in xs)
    b = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / vx if vx else 0
    return my - b * mx, b

def table():
    runs = [json.load(open(f)) for f in sorted(glob.glob(f"{OUT}/*.json")) if not f.endswith(".actions.json")]
    runs.sort(key=lambda m: (m["name"].split("-")[0], int(re.sub(r"\D", "", m["name"].split("-")[1]) or 0)))
    rows = ["### cold lint by size", "", "| run | wall s | analysis s | execution s | critical path s | server CPU s | sandboxed CPU s | worker CPU s | requests | worker s (sum of totals) | workers peak RSS MB | analysis actions | inputs each | summaries each | KB args each |", "|---" * 15 + "|"]
    for m in runs:
        tl = [parse_line(*l.rstrip("\n").split("\t", 1)) for l in open(f"{OUT}/{m['name']}.timing.tsv")]
        acts = json.load(open(f"{OUT}/{m['name']}.actions.json")); p = m["profile"]
        rows.append(f"| {m['name']} | {m['wall']:.1f} | {p.get('analysis', 0):.1f} | {p.get('execution', 0):.1f} | {p['critical'][1]:.1f} | {m['server_cpu']:.1f} | {m['children_cpu']:.1f} | {m['workers_cpu']:.1f} | {len(tl)} | {sum(x['total'] for x in tl) / 1000:.1f} | {m['workers_rss_peak_mb']:.0f} | {len(acts)} | {st.mean([a['inputs'] for a in acts] or [0]):.0f} | {st.mean([a['summaries'] for a in acts] or [0]):.0f} | {st.mean([a['argbytes'] for a in acts] or [0]) / 1024:.1f} |")
    rows += ["", "### per request against its closure: total ms = a + b x summaries (least squares), and each phase's own slope", ""]
    for m in runs:
        tl = [parse_line(*l.rstrip("\n").split("\t", 1)) for l in open(f"{OUT}/{m['name']}.timing.tsv")]
        for mn in sorted({x["mn"] for x in tl}):
            xs = [x for x in tl if x["mn"] == mn and x["summaries"] >= 0]
            if len(xs) < 3: continue
            a, b = fit([x["summaries"] for x in xs], [x["total"] for x in xs])
            phases = sorted({k for x in xs for k in x["phases"]})
            sl = []
            for k in phases:
                pa, pb = fit([x["summaries"] for x in xs], [x["phases"].get(k, 0) for x in xs]); tot = sum(x["phases"].get(k, 0) for x in xs) / 1000
                sl.append((pb, f"{k} {tot:.1f} s ({pa:.1f} + {pb * 1000:.0f} us/summary)"))
            deep = [x for x in xs if x["summaries"] >= 0.8 * max(y["summaries"] for y in xs)]; shallow = [x for x in xs if x["summaries"] <= 0.2 * max(y["summaries"] for y in xs)]
            rows.append(f"- {m['name']} {mn}: {len(xs)} requests, {sum(x['total'] for x in xs) / 1000:.1f} s; total = {a:.1f} ms + {b * 1000:.0f} us x summaries; "
                        f"median shallow {st.median([x['total'] for x in shallow] or [0])} ms (<= {0.2 * max(y['summaries'] for y in xs):.0f} summaries), deep {st.median([x['total'] for x in deep] or [0])} ms; "
                        f"by slope: " + "; ".join(s for _, s in sorted(sl, reverse=True)))
    rows += ["", "### Bazel profile, largest categories (count, seconds), deepest run of each arm", ""]
    for arm in sorted({m["name"].split("-")[0] for m in runs}):
        m = [r for r in runs if r["name"].split("-")[0] == arm][-1]
        rows.append(f"- {m['name']}: " + "; ".join(f"{k} {v[0]} / {v[1]:.1f}" for k, v in list(m["profile"]["cats"].items())[:18]))
    emit("\n".join(rows) + "\n")

if __name__ == "__main__":
    if sys.argv[1] == "run": run(*sys.argv[2:5])
    elif sys.argv[1] == "table": table()
    else: sys.exit(__doc__)
