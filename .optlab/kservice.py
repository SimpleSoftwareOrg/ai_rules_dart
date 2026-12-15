#!/usr/bin/env python3
"""Does the JIT VM pay at start-up for the kernel service sitting beside it? kservice.py SDK_DIR ROUNDS PROGRAM...
Copies SDK_DIR twice (one copy without bin/snapshots/kernel-service.dart.snapshot) and times `dartvm` and `dart` on each
PROGRAM (a .dill or an app-JIT .jit) from both copies, rotating; wall and CPU of the child."""
import os, resource, shutil, statistics as st, subprocess, sys, time, json
sdk, rounds, progs = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
T = os.environ["RUNNER_TEMP"]; OUT = os.environ["GITHUB_WORKSPACE"] + "/optlab-out"
def say(t): print(t, flush=True); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
copies = {}
for name, drop in (("with", False), ("without", True)):
    d = f"{T}/sdk-{name}"; shutil.rmtree(d, ignore_errors=True)
    for sub in ("bin", "lib", "version"):
        src = f"{sdk}/{sub}"
        if os.path.isdir(src): shutil.copytree(src, f"{d}/{sub}", symlinks=False)
        elif os.path.exists(src): os.makedirs(d, exist_ok=True); shutil.copy(src, f"{d}/{sub}")
    if drop: os.remove(f"{d}/bin/snapshots/kernel-service.dart.snapshot")
    copies[name] = d
env = {"PATH": "/usr/bin:/bin", "HOME": T}
def run(argv):
    u = resource.getrusage(resource.RUSAGE_CHILDREN); t = time.perf_counter()
    r = subprocess.run(argv, env=env, cwd=T, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    w = time.perf_counter() - t; v = resource.getrusage(resource.RUSAGE_CHILDREN)
    return w * 1000, (v.ru_utime + v.ru_stime - u.ru_utime - u.ru_stime) * 1000, r.returncode, r.stdout.decode(errors="replace")
arms = {}
for p in progs:
    for vm in ("dartvm", "dart"):
        for name, d in copies.items():
            if p.endswith(".jit") and vm == "dart" and not os.path.exists(f"{d}/bin/dartvm"): continue
            argv = [f"{d}/bin/{vm}", p]
            w, c, rc, out = run(argv)
            say(f"{os.path.basename(p)} {vm} {name} kernel service: exit {rc}, prints {out.strip()[-60:]!r}")
            if rc == 0: arms[(os.path.basename(p), vm, name)] = argv
S = {k: [] for k in arms}; keys = list(arms)
for i in range(rounds):
    k0 = i % len(keys)
    for k in keys[k0:] + keys[:k0]:
        w, c, rc, _ = run(arms[k]); S[k].append((w, c))
say(f"\n### the VM with and without the kernel service beside it, {rounds} rounds\n\n| program | VM | kernel service | wall ms | IQR | CPU ms |\n|---|---|---|---|---|---|")
for k in keys:
    w = [a for a, _ in S[k]]; c = [b for _, b in S[k]]; q = st.quantiles(w, n=4)
    say(f"| {k[0]} | {k[1]} | {k[2]} | {st.median(w):.1f} | {q[2]-q[0]:.1f} | {st.median(c):.1f} |")
for prog in sorted({k[0] for k in keys}):
    for vm in ("dartvm", "dart"):
        a, b = S.get((prog, vm, "with")), S.get((prog, vm, "without"))
        if not a or not b: continue
        d = [y[0] - x[0] for x, y in zip(a, b)]; dc = [y[1] - x[1] for x, y in zip(a, b)]
        say(f"{prog} {vm}: without minus with, wall {st.median(d):+.1f} ms (faster in {sum(x < 0 for x in d)}/{len(d)}), CPU {st.median(dc):+.1f} ms (less in {sum(x < 0 for x in dc)}/{len(dc)})")
json.dump({"|".join(k): v for k, v in S.items()}, open(OUT + "/kservice.json", "w"))
