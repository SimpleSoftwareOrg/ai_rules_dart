#!/usr/bin/env python3
"""memwatch.py CGROUP_DIR OUT_PREFIX [INTERVAL]: samples a cgroup v2 until OUT_PREFIX.stop exists.

Per sample: the cgroup's memory.current, anon, file, swap, and the RSS of every process in it, by kind (program and
script, `[worker]` for --persistent_worker). Writes OUT_PREFIX.json (peaks, events, stat) and OUT_PREFIX.csv (timeline)."""
import collections, json, os, sys, time

cg, out = sys.argv[1], sys.argv[2]
iv = float(sys.argv[3]) if len(sys.argv) > 3 else 0.25
WRAP = {"linux-sandbox", "process-wrapper", "env", "bash", "sh", "timeout", "taskset"}
VM = {"dart", "dartaotruntime", "dartvm", "java", "python3", "flutter_tester", "gen_snapshot", "frontend_server"}


def rd(p, d=""):
    try:
        with open(p) as f:
            return f.read()
    except OSError:
        return d


def kv(p):
    r = {}
    for line in rd(p).splitlines():
        a = line.split()
        if len(a) == 2 and a[1].isdigit():
            r[a[0]] = int(a[1])
    return r


def pids():
    s = set()
    for d, _, fs in os.walk(cg):
        if "cgroup.procs" in fs:
            s.update(int(x) for x in rd(os.path.join(d, "cgroup.procs")).split() if x.strip())
    return s


def kind(argv):
    if not argv:
        return "?"
    b = os.path.basename(argv[0])
    if b == "java" and any("server.jar" in a for a in argv):
        k = "bazel-server"
    elif b in VM or b in WRAP:
        rest = [a for a in argv[1:] if not a.startswith("-")]
        k = b + (" " + os.path.basename(rest[0]) if rest and b not in WRAP else "")
        if b in WRAP:
            k = b
    else:
        k = b
    if "--persistent_worker" in argv:
        k += " [worker]"
    return k[:90]


names = {}
peak = {"current": 0, "anon": 0, "file": 0, "swap": 0, "rss_sum": 0}
peak_at = {}
kind_peak_sum = collections.Counter()      # largest sum of RSS of one kind in one sample, MB
kind_peak_n = collections.Counter()        # most processes of one kind at once
kind_max_proc = collections.Counter()      # largest RSS of one process of a kind, MB
kind_seen = collections.Counter()          # distinct processes of a kind
at_peak = {}                               # by kind: RSS sum at the sample of the highest anon+swap
t0 = time.time()
csv = open(out + ".csv", "w")
csv.write("t,current_mb,anon_mb,file_mb,swap_mb,rss_sum_mb,procs,workers,worker_rss_mb\n")
last_csv = -1.0
while not os.path.exists(out + ".stop"):
    t = time.time() - t0
    st = kv(os.path.join(cg, "memory.stat"))
    cur = int(rd(os.path.join(cg, "memory.current"), "0") or 0)
    sw = int(rd(os.path.join(cg, "memory.swap.current"), "0") or 0)
    anon, fil = st.get("anon", 0), st.get("file", 0)
    by = collections.Counter(); n = collections.Counter(); rss_sum = 0; wn = 0; wr = 0
    for p in pids():
        if p not in names:
            argv = rd(f"/proc/{p}/cmdline").split("\0")[:-1]
            if not argv:
                continue
            names[p] = kind(argv); kind_seen[names[p]] += 1
        s = rd(f"/proc/{p}/status")
        rss = 0
        for line in s.splitlines():
            if line.startswith("VmRSS:"):
                rss = int(line.split()[1]) // 1024
        k = names[p]; by[k] += rss; n[k] += 1; rss_sum += rss
        kind_max_proc[k] = max(kind_max_proc[k], rss)
        if k.endswith("[worker]"):
            wn += 1; wr += rss
    for k in by:
        kind_peak_sum[k] = max(kind_peak_sum[k], by[k]); kind_peak_n[k] = max(kind_peak_n[k], n[k])
    mb = lambda x: x >> 20
    for key, v in (("current", mb(cur)), ("anon", mb(anon)), ("file", mb(fil)), ("swap", mb(sw)), ("rss_sum", rss_sum)):
        if v > peak[key]:
            peak[key] = v; peak_at[key] = round(t, 1)
    if mb(anon) + mb(sw) >= peak.get("anon_swap", 0):
        peak["anon_swap"] = mb(anon) + mb(sw); peak_at["anon_swap"] = round(t, 1); at_peak = dict(by.most_common(12))
    if t - last_csv >= 1.0:
        csv.write(f"{t:.1f},{mb(cur)},{mb(anon)},{mb(fil)},{mb(sw)},{rss_sum},{sum(n.values())},{wn},{wr}\n"); csv.flush(); last_csv = t
    time.sleep(iv)
res = {
    "seconds": round(time.time() - t0, 1), "peak_mb": peak, "peak_at_s": peak_at,
    "memory.peak_mb": int(rd(os.path.join(cg, "memory.peak"), "0") or 0) >> 20,
    "memory.swap.peak_mb": int(rd(os.path.join(cg, "memory.swap.peak"), "0") or 0) >> 20,
    "events": kv(os.path.join(cg, "memory.events")),
    "stat": {k: v for k, v in kv(os.path.join(cg, "memory.stat")).items() if k in (
        "pgmajfault", "pgfault", "workingset_refault_anon", "workingset_refault_file", "pswpin", "pswpout", "pgscan", "pgsteal")},
    "kind_peak_sum_mb": dict(kind_peak_sum.most_common(25)), "kind_peak_n": dict(kind_peak_n.most_common(25)),
    "kind_max_proc_mb": dict(kind_max_proc.most_common(25)), "kind_seen": dict(kind_seen.most_common(25)),
    "by_kind_at_peak_mb": at_peak,
}
json.dump(res, open(out + ".json", "w"), indent=1)
print(json.dumps(res, indent=1))
