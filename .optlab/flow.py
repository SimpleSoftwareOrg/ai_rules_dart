#!/usr/bin/env python3
"""Paired Bazel flows over one generated workspace per arm: `flow.py NAME FLOW ROUNDS ARM=WORKSPACE...`."""
import glob, gzip, json, math, os, re, statistics as st, subprocess, sys, time
name, flow, rounds = sys.argv[1], sys.argv[2], int(sys.argv[3]); arms = [a.split("=", 1) for a in sys.argv[4:]]
ASPECT = ["--aspects=" + os.environ.get("RULES", "@rules_dart") + "//dart:analyze.bzl%dart_analyze", "--output_groups=" + os.environ.get("GROUPS_", "+dart_analyze,+dart_format")]
TARGETS = os.environ.get("TARGETS", "//...").split()
def bz(ws, *a, check=True):
    r = subprocess.run(["bazel", "--host_jvm_args=-Xmx2500m", *a], cwd=ws, capture_output=True, text=True)
    if check and r.returncode: print(r.stderr[-4000:]); sys.exit(f"bazel {a[0]} failed in {ws}")
    return r
n = [0]; OB = {}
# A body edit changes the body of a function that is already there: as dart format writes it (the format check of the
# lint fails otherwise), and added by an untimed build before the first round (prime), else round 1 is an API edit.
def body_fn(k): return f"int optlab() {{\n  return {k};\n}}\n"
def worker_logs(ws):  # the --worker-timing lines of this build: WTIME=1 notes the log sizes before it and sums the request totals written after
    if ws not in OB: OB[ws] = bz(ws, "info", "output_base").stdout.strip()
    return glob.glob(f"{OB[ws]}/bazel-workers/worker-*.log")
def measure(ws, final=False):
    n[0] += 1; prof = f"{ws}/.prof.gz"
    if flow == "analysis": args = ["build", "--nobuild", f"--define=bench_salt=r{n[0]}"]
    elif flow == "restart": bz(ws, "shutdown"); args = ["build"]
    elif flow in ("cold-touch", "warm-touch"):
        if flow == "cold-touch": bz(ws, "shutdown")
        for f in glob.glob(f"{ws}/{os.environ['TOUCH']}"): open(f, "a").write(f"// {n[0]}\n")
        args = ["build"]
    elif flow == "baseline-edit":
        json.dump({**{f"legacy/lib/f{i}.dart": {"comment_references": 2, "public_member_api_docs": 5} for i in range(120)}, "legacy/lib/edited.dart": {"comment_references": n[0]}}, open(f"{ws}/analysis_baseline.json", "w"))
        args = ["build"]
    elif flow == "clean":
        bz(ws, "clean"); args = ["build"]
        if os.path.isdir(ws + ".cache"):  # Bazel writes to a disk cache whatever the flags say: a fresh copy per build
            subprocess.run(["rm", "-r", "-f", ws + ".run"], check=True); subprocess.run(["cp", "-r", ws + ".cache", ws + ".run"], check=True)
    elif flow in ("api-edit", "body-edit"):
        f = f"{ws}/{os.environ['EDIT']}"; t0 = open(f).read().split("\n// optlab\n")[0]
        open(f, "w").write(t0 + "\n// optlab\n" + (f"int optlab{n[0]}() => 1;\n" if flow == "api-edit" else body_fn(n[0])))
        args = ["build"]
    elif flow == "touch-all":
        for f in glob.glob(f"{ws}/l*/*/lib/x.dart") + glob.glob(f"{ws}/l*/lib/x.dart"): open(f, "a").write(f"// {n[0]}\n")
        args = ["build"]
    elif flow == "options-edit":  # the root options' lint rules toggle between two sets: analysis must run again, formatting need not
        f = f"{ws}/analysis_options.yaml"; t0 = open(f).read().split("\n# optlab\n")[0].rstrip("\n") + "\n"
        rules = ["avoid_print"] + (["prefer_single_quotes"] if n[0] % 2 else [])
        open(f, "w").write(t0 + "\n# optlab\nlinter:\n  rules:\n" + "".join(f"    - {r}\n" for r in rules))
        args = ["build"]
    elif flow == "noop": args = ["build"]
    else: sys.exit("unknown flow")
    if os.environ.get("CMD"): args[0] = os.environ["CMD"]
    if os.environ.get("WTIME"):
        sizes = {f: os.path.getsize(f) for f in worker_logs(ws)}
    t = time.perf_counter(); r = bz(ws, *args, *([] if os.environ.get("CMD") else ASPECT), "--noshow_progress", f"--profile={prof}", *os.environ.get("FLAGS", "").replace("{ws}", ws).split(), *TARGETS); wall = time.perf_counter() - t
    ev = json.load(gzip.open(prof))["traceEvents"]; ph = [(e["name"], e["ts"] / 1e6) for e in ev if e.get("cat") == "build phase marker"]
    m = {"wall": wall}
    for k in os.environ.get("COUNT", "").split():  # actions that ran and their seconds
        d = [e.get("dur", 0) / 1e6 for e in ev if e.get("cat") == "action processing" and e.get("args", {}).get("mnemonic") == k]; m["n " + k] = len(d); m["s " + k] = sum(d)
    first = min((e["ts"] / 1e6 for e in ev if e.get("cat") == "action processing" and "ts" in e), default=None)
    for (a, x), (_, y) in zip(ph, ph[1:] + [("end", max(e["ts"] + e.get("dur", 0) for e in ev if "ts" in e) / 1e6)]):
        if a.startswith("Load and analyze"): m["analysis"] = y - x
        if a.startswith(("Prepare", "Build artifacts")): m["execution"] = m.get("execution", 0) + y - x
        if a.startswith("Load, analyze"):  # Bazel 9 (Skymeld): one merged phase; analysis = up to the first action
            cut = min(max(first if first is not None else y, x), y); m["analysis"] = cut - x; m["execution"] = m.get("execution", 0) + y - cut
    if os.environ.get("WTIME"):
        for f in worker_logs(ws):
            h = open(f, errors="replace"); h.seek(sizes.get(f, 0))
            mn = re.search(r"worker-\d+-(\w+)\.log", f).group(1); tot = [int(x) / 1000 for x in re.findall(r": timing \S+ total=(\d+)ms", h.read())]
            m["w " + mn] = m.get("w " + mn, 0) + sum(tot); m["r " + mn] = m.get("r " + mn, 0) + len(tot)
    if flow == "analysis": m["heap_mb"] = float(re.sub("[^0-9]", "", bz(ws, "info", "used-heap-size-after-gc").stdout))
    s = [l for l in r.stderr.splitlines() if re.search(r"\d process", l) or "aspect application" in l]
    pl = [l for l in s if re.search(r"\d process", l)]
    if pl:  # spawns that ran: the "N processes: ..." line, worker ones apart
        g = re.search(r"(\d[\d,]*) worker", pl[-1]); m["worker spawns"] = int(g.group(1).replace(",", "")) if g else 0
        g = re.search(r"(\d[\d,]*) process", pl[-1]); m["processes"] = int(g.group(1).replace(",", "")) if g else 0
    if flow == "clean" and not final: bz(ws, "clean")  # its idle workers go too; the last round keeps bazel-bin for later sections
    return m, s
S = {a: [] for a, _ in arms}; last = {}
if flow == "body-edit":  # prime: the function the rounds edit, built once
    for a, ws in arms:
        f = f"{ws}/{os.environ['EDIT']}"; t0 = open(f).read().split("\n// optlab\n")[0]; open(f, "w").write(t0 + "\n// optlab\n" + body_fn(0))
        bz(ws, "build", *ASPECT, "--noshow_progress", *os.environ.get("FLAGS", "").replace("{ws}", ws).split(), *TARGETS)
T0 = time.perf_counter(); BUDGET = float(os.environ.get('BUDGET', '1e9'))
for i in range(rounds):
    if time.perf_counter() - T0 > BUDGET: print('time budget used up'); break
    for a, ws in (arms if i % 2 == 0 else arms[::-1]):
        if os.environ.get("PHASE"): open(os.environ["PHASE"], "w").write(f"{name}-{i:02d}-{a}")  # for life.py sample / pairs
        m, last[a] = measure(ws, final=i == rounds - 1); S[a].append(m); print(i, a, {k: round(v, 2) for k, v in m.items()}, flush=True)
base = arms[0][0]
rows = [f"### {name}: {flow}, {len(S[base])} alternating rounds", "", f"| arm | metric | median | difference to {base} (median of pairs) | change | IQR of {base} | better in | sign test p |", "|---|---|---|---|---|---|---|---|"]
for a, _ in arms:
    for k in S[base][0]:
        x, y = [m.get(k, 0) for m in S[base]], [m.get(k, 0) for m in S[a]]
        if a == base: rows.append(f"| {a} | {k} | {st.median(x):.2f} | | | | | |"); continue
        d = [v - u for u, v in zip(x, y)]; nz = [v for v in d if v]; K = len(nz); w = sum(v < 0 for v in d); e = max(w, K - w)
        p = min(1, 2 * sum(math.comb(K, j) for j in range(e, K + 1)) / 2 ** K) if K else 1; q = st.quantiles(x, n=4)
        rows.append(f"| {a} | {k} | {st.median(y):.2f} | {st.median(d):+.2f} | {100 * st.median(d) / (st.median(x) or 1):+.1f}% | {q[2] - q[0]:.2f} | {w}/{len(d)} | {p:.3f} |")
for a in last: rows.append(f"\n- {a}: " + " / ".join(last[a]))
t = "\n".join(rows) + "\n"; print(t)
if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
json.dump(S, open(os.path.join(os.environ["GITHUB_WORKSPACE"], "optlab-out", name + ".json"), "w"))
