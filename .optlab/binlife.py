#!/usr/bin/env python3
"""The life of a dart_binary from `bazel run` to its program, by mode.
binlife.py WORKSPACE ROUNDS TARGET...   (targets of //bin, e.g. auto jit aot exe_src)
Per target, in rotating order: `bazel run` (nothing to build), the `--script_path` script of that run (what bazel run
execs, without the Bazel client), the launcher alone, and the compiled output started directly. Then one strace each."""
import os, re, shutil, statistics as st, subprocess, sys, time, glob, json
ws, rounds, targets = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
T = os.environ["RUNNER_TEMP"]; OUT = os.environ["GITHUB_WORKSPACE"] + "/optlab-out"; os.makedirs(OUT + "/logs", exist_ok=True)
def say(t): print(t, flush=True); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
def sh(*a, **k): return subprocess.run(a, cwd=ws, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True, **k).stdout.decode()
mac = sys.platform == "darwin"
root = sh("bazel", "info", "execution_root").strip()
ob = sh("bazel", "info", "output_base").strip()
sdk = sorted(glob.glob(ob + "/external/*/bin/dart"))
sdk = [p for p in sdk if os.path.isfile(p) and "rules_dart" in p] or sdk
dart = sdk[0]; aotrt = os.path.join(os.path.dirname(dart), "dartaotruntime"); dartvm = os.path.join(os.path.dirname(dart), "dartvm")
say(f"SDK: {dart} (dartvm {'there' if os.path.exists(dartvm) else 'absent'})")
ways = {}
for t in targets:
    script = f"{T}/run-{t}.sh"
    subprocess.run(["bazel", "run", f"--script_path={script}", f"//bin:{t}"], cwd=ws, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    text = open(script).read()
    files = [l for l in sh("bazel", "cquery", f"//bin:{t}", "--output=files").split("\n") if l.startswith("bazel-out/")]
    d = os.path.dirname(root + "/" + files[0])
    listing = sorted(x for x in os.listdir(d) if x.startswith(t))
    m = re.search(r"exec env .*? (\S+)( \"\$@\")?\s*$", text.strip(), re.S)
    launcher = (m[1] if m else "").strip("'")
    say(f"{t}: outputs {files}; in its directory: {listing}; script execs {launcher or '?'}")
    open(f"{OUT}/logs/run-{t}.sh", "w").write(text)
    w = {"bazel run": ["bazel", "run", "--ui_event_filters=-info", "--noshow_progress", f"//bin:{t}"],
         "run script": ["bash", script]}
    cwd_run = re.search(r"cd (\S+) &&", text); cwd_run = cwd_run[1].strip("'") if cwd_run else ws
    rf_env = {"PATH": "/usr/bin:/bin", "HOME": T}
    if launcher: w["launcher alone, in runfiles"] = [launcher]
    def has(ext): return [d + "/" + x for x in listing if x.endswith(ext)]
    if t.startswith("exe"):
        exe = [d + "/" + x for x in listing if x == t or x == t + ".exe"]
        if exe: w["output direct"] = [exe[0]]
    elif has(".jit"):
        w["output direct: dart x.jit"] = [dart, has(".jit")[0]]
        if os.path.exists(dartvm): w["output direct: dartvm x.jit"] = [dartvm, has(".jit")[0]]
    elif has(".aot"):
        w["output direct: dartaotruntime x.aot"] = [aotrt, has(".aot")[0]]
    elif has(".dill"):
        w["output direct: dart x.dill"] = [dart, has(".dill")[0]]
        if os.path.exists(dartvm): w["output direct: dartvm x.dill"] = [dartvm, has(".dill")[0]]
    for k, argv in w.items():
        cwd = ws if k == "bazel run" else (cwd_run if k.startswith("launcher") else T)
        env = {**os.environ} if k in ("bazel run", "run script") else rf_env
        r = subprocess.run(argv, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if r.returncode:
            say(f"{t}: `{k}` fails with {r.returncode}, left out: " + r.stdout.decode(errors="replace")[-800:])
            continue
        ways[(t, k)] = (argv, cwd, env, r.stdout.decode(errors="replace").strip()[-60:])
S = {k: [] for k in ways}
keys = list(ways)
for i in range(rounds):
    k0 = i % len(keys)
    for k in keys[k0:] + keys[:k0]:
        argv, cwd, env, _ = ways[k]
        t0 = time.perf_counter(); subprocess.run(argv, cwd=cwd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True); S[k].append(time.perf_counter() - t0)
say(f"\n### life of a dart_binary, {rounds} rounds, rotating order ({'macOS' if mac else 'Linux'})\n\n| target | way | wall ms, median | IQR | program prints |\n|---|---|---|---|---|")
for k in keys:
    x = [v * 1000 for v in S[k]]; q = st.quantiles(x, n=4)
    say(f"| {k[0]} | {k[1]} | {st.median(x):.1f} | {q[2]-q[0]:.1f} | {ways[k][3][-20:]!r} |")
json.dump({f"{a}|{b}": v for (a, b), v in S.items()}, open(f"{OUT}/binlife-{'mac' if mac else 'linux'}.json", "w"))
# one trace of each run script: when each process starts and ends
tracer = shutil.which("strace")
for t in targets:
    k = (t, "run script")
    if k not in ways or not tracer: continue
    argv, cwd, env, _ = ways[k]; log = f"{OUT}/logs/strace-{t}.txt"
    subprocess.run([tracer, "-f", "-ttt", "-e", "trace=execve,exit_group,openat", "-o", log] + argv, cwd=cwd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    t0 = None; ev = []; opens = 0; rf = 0
    for line in open(log, errors="replace"):
        m = re.match(r"(\d+) +(\d+\.\d+) (execve|exit_group|openat)\((.*)", line)
        if not m: continue
        tt = float(m[2]); t0 = t0 or tt
        if m[3] == "openat":
            opens += 1; rf += "runfiles" in m[4]; continue
        if m[3] == "execve" and "= -1" in line: continue
        words = [x.rsplit("/", 1)[-1] for x in re.findall(r'"([^"]*)"', m[4])]
        ev.append(f"{1000*(tt-t0):.1f} ms {'+' if m[3]=='execve' else '-'}{m[1][-4:]} {' '.join(words[:3])[:60]}")
    say(f"\n{t}, one traced run ({opens} openat, {rf} of them under runfiles): " + " | ".join(ev))
