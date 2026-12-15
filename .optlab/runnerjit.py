#!/usr/bin/env python3
"""What the runner isolate of a package:test test still JIT-compiles with the trained runner snapshot, per arm (each arm
a workspace built from another tree): the VM as the launcher starts it, timed alone, and one run with the VM's timeline,
compile events counted by isolate and by library. (Built from suitesnap.py; snapshot arms B and C skipped.)
runnerjit.py REPS NAME=WORKSPACE:SCRIPT ...   SCRIPT: `bazel run --script_path` of the test.
Arms per test: A the VM as the launcher starts it (runner snapshot + the suite's kernel); B the same runner with the suite
replaced by an app-JIT snapshot of the suite made with --compile_all (spawnUri loads a JIT snapshot by its contents);
C the snapshot made from a plain run (only what `main` reaches before it fails without a runner)."""
import json, os, re, shutil, statistics as st, subprocess, sys, time
T = os.environ["RUNNER_TEMP"]; OUT = os.environ["GITHUB_WORKSPACE"] + "/optlab-out"; reps = int(sys.argv[1])
def say(t): print(t, flush=True); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
def timed(argv, env, cwd, ok=(0,)):
    t = time.perf_counter(); r = subprocess.run(argv, env=env, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    w = time.perf_counter() - t
    return w, r.returncode, r.stdout.decode(errors="replace")
class Arm:
    def __init__(s, name, ws, script):
        s.name = name; text = open(script).read()
        env = {k: v.strip("'") for k, v in re.findall(r"\b(RULES_DART_\w+)=('[^']*'|[^\s'\\]*)", text)}
        rf = re.search(r"RUNFILES_DIR=('[^']*'|\S+)", text)[1].strip("'"); binary = re.search(r"TEST_BINARY=('[^']*'|\S+)", text)[1].strip("'")
        root = subprocess.run(["bazel", "info", "execution_root"], cwd=ws, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout.decode().strip()
        rf = rf if rf.startswith("/") else root + "/" + rf; s.rf = f"{T}/ss-{name}.runfiles"; shutil.rmtree(s.rf, ignore_errors=True); subprocess.run(["cp", "-a", rf, s.rf], check=True)
        for m in (s.rf + "/MANIFEST", s.rf + "/_repo_mapping.manifest"):
            if os.path.lexists(m): os.remove(m)
        s.cwd = s.rf + "/_main"; s.bin = s.cwd + "/" + binary; s.dart = s.rf + "/" + env["RULES_DART_DART"]; s.real = os.path.realpath(rf + "/" + env["RULES_DART_DART"])
        s.tmp = f"{T}/ss-{name}-tmp"; os.makedirs(s.tmp, exist_ok=True)
        s.env = {"PATH": "/usr/bin:/bin", "HOME": T, "TEST_TMPDIR": s.tmp, "TEST_SRCDIR": s.rf, "RUNFILES_DIR": s.rf, "TEST_WORKSPACE": "_main", "TEST_TIMEOUT": "300", "XML_OUTPUT_FILE": s.tmp + "/test.xml", **env}
        shim = f"{T}/ss-shim-{name}"; s.keep = f"{T}/ss-{name}-pre"; shutil.rmtree(s.keep, ignore_errors=True)
        open(shim, "w").write(f"""#!/bin/bash
printf '%s\\0' "$@" > {T}/ss-argv-{name}
for a in "$@"; do case "$a" in --precompiled=*) cp -aL "${{a#--precompiled=}}" {s.keep};; esac; done
""")
        os.chmod(shim, 0o755); os.remove(s.dart); os.symlink(shim, s.dart)
        subprocess.run([s.bin], env=s.env, cwd=s.cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.remove(s.dart); os.symlink(s.real, s.dart)
        argv = open(f"{T}/ss-argv-{name}").read().split("\0")[:-1]
        s.argv = ["--file-reporter=json:" + s.tmp + "/r.json" if x.startswith("--file-reporter") else x for x in argv]
        pre = next(x for x in s.argv if x.startswith("--precompiled="))[len("--precompiled="):]
        s.test_path = [x for x in s.argv if not x.startswith("-")][-1]
        s.dill_rel = s.test_path + ".vm_test.vm.app.dill"
        s.vmenv = {**s.env, "DART_TEST_CONFIG": s.tmp + "/none"}
        say(f"{name}: VM argv: " + " ".join(os.path.basename(x) if "/" in x else x for x in s.argv)[:300])
        s.variants = {"A kernel suite": s.with_pre(s.keep)}
        dill = f"{s.keep}/{s.dill_rel}"
        say(f"{name}: suite kernel {os.path.getsize(dill)/1e6:.2f} MB")
        pkgs = f"{s.keep}/.dart_tool/package_config.json"
        for tag, extra in ():
            snap = f"{T}/ss-{name}-{len(extra)}.jit"
            w, rc, out = timed([s.real, "--snapshot-kind=app-jit", f"--snapshot={snap}", "--enable-asserts"] + ([f"--packages={pkgs}"] if os.path.exists(pkgs) else []) + extra + [dill], s.vmenv, s.cwd, ok=range(256))
            if not os.path.exists(snap):
                say(f"{name}: {tag}: no snapshot written (exit {rc}): {out[-600:]}"); continue
            say(f"{name}: {tag}: written in {w:.2f} s (exit {rc}), {os.path.getsize(snap)/1e6:.1f} MB")
            d = f"{T}/ss-{name}-pre-{len(extra)}"; shutil.rmtree(d, ignore_errors=True); shutil.copytree(s.keep, d, symlinks=True)
            os.remove(f"{d}/{s.dill_rel}"); shutil.copy(snap, f"{d}/{s.dill_rel}")
            s.variants[tag] = s.with_pre(d)
        for tag in list(s.variants):
            w, rc, out = timed(s.variants[tag], s.vmenv, s.cwd)
            ok = rc == 0 and re.search(r"All tests passed|\+\d+: All", out)
            if not ok:
                say(f"{name}: {tag} does not pass (exit {rc}), left out: {out[-700:]}"); del s.variants[tag]
            else: say(f"{name}: {tag} passes: {out.strip().splitlines()[-1][-80:]}")
    def with_pre(s, d):
        return [s.real] + ["--precompiled=" + d if x.startswith("--precompiled=") else x for x in s.argv]
arms = []
for a in sys.argv[2:]:
    n, v = a.split("=", 1); ws, script = v.rsplit(":", 1); arms.append(Arm(n, ws, script))
P = {}
for i in range(reps + 1):
    for s in (arms if i % 2 else arms[::-1]):
        vs = list(s.variants.items()); vs = vs if i % 2 else vs[::-1]
        for tag, argv in vs:
            w, rc, out = timed(argv, s.vmenv, s.cwd)
            if rc: sys.exit(f"{s.name} {tag} failed during the measurement: {out[-1500:]}")
            if i: P.setdefault(f"{s.name}: {tag}", []).append(w * 1000)
say(f"\n### the suite isolate from a snapshot, {reps} repetitions, the VM alone (no launcher)\n\n| arm | wall ms, median | IQR |\n|---|---|---|")
for k, x in P.items():
    q = st.quantiles(x, n=4); say(f"| {k} | {st.median(x):.1f} | {q[2]-q[0]:.1f} |")
json.dump(P, open(OUT + "/suitesnap.json", "w"))
# which isolate groups compile what: names from the timeline, then the same VM from an SDK copy without the kernel service
import collections, resource
def groups(s, argv, tag):
    f = f"{OUT}/timeline-{s.name}-{tag}.json"
    subprocess.run([argv[0], "--timeline_recorder=file:" + f, "--timeline_streams=Compiler,Isolate,API,Dart,Debugger,GC,VM"] + argv[1:], env=s.vmenv, cwd=s.cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    ev = json.load(open(f)); ev = ev["traceEvents"] if isinstance(ev, dict) else ev
    g = collections.defaultdict(lambda: {"compile": 0, "names": collections.Counter(), "args": set(), "tids": set()})
    tidname = {e["tid"]: e["args"].get("name") for e in ev if e.get("ph") == "M" and e.get("name") == "thread_name"}
    for e in ev:
        a = e.get("args") or {}; k = a.get("isolateGroupId") or "-"
        if "ompile" in e.get("name", "") and e.get("ph") in ("B", "X"): g[k]["compile"] += 1
        g[k]["names"][e.get("name")] += 1; g[k]["tids"].add(tidname.get(e.get("tid"), str(e.get("tid"))))
        for kk, vv in a.items():
            if kk not in ("isolateId", "isolateGroupId") and isinstance(vv, str) and len(g[k]["args"]) < 12: g[k]["args"].add(f"{kk}={vv[:80]}")
    for k, v in sorted(g.items(), key=lambda x: -x[1]["compile"]):
        say(f"{s.name} {tag} group {k}: {v['compile']} compiles; events {dict(v['names'].most_common(8))}; threads {sorted(v['tids'])[:6]}; args {sorted(v['args'])[:12]}")
def cpu_run(argv, s, reps):
    W, C = [], []
    for _ in range(reps):
        u = resource.getrusage(resource.RUSAGE_CHILDREN); t = time.perf_counter()
        r = subprocess.run(argv, env=s.vmenv, cwd=s.cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        w = time.perf_counter() - t; v = resource.getrusage(resource.RUSAGE_CHILDREN)
        if r.returncode: return None
        W.append(w * 1000); C.append((v.ru_utime + v.ru_stime - u.ru_utime - u.ru_stime) * 1000)
    return W, C
for s in arms:
    argv = s.variants["A kernel suite"]
    sdk = os.path.dirname(os.path.dirname(s.real))
    say(f"{s.name}: SDK {sdk}; service snapshots there: {sorted(x for x in os.listdir(sdk + '/bin/snapshots') if 'service' in x)}")
    full = f"{T}/sdk-copy-{s.name}"; shutil.rmtree(full, ignore_errors=True); shutil.copytree(sdk, full, symlinks=False)
    lean = f"{T}/sdk-noservice-{s.name}"; shutil.rmtree(lean, ignore_errors=True); shutil.copytree(sdk, lean, symlinks=False, ignore=shutil.ignore_patterns("dart_runtime_service*"))
    exe = os.path.basename(s.real)
    arms2 = {"sdk copy": [full + "/bin/" + exe] + argv[1:], "copy without dart_runtime_service_vm": [lean + "/bin/" + exe] + argv[1:],
             "copy, --disable-experimental-vm-service": [full + "/bin/" + exe, "--disable-experimental-vm-service"] + argv[1:]}
    for tag, a in arms2.items():
        try: groups(s, a, tag)
        except Exception as e: say(f"{s.name} {tag}: no timeline ({e})")
    R = {k: [] for k in arms2}
    for i in range(10):
        ks = list(arms2) if i % 2 else list(arms2)[::-1]
        for tag in ks:
            x = cpu_run(arms2[tag], s, 2)
            if x is None: say(f"{s.name} {tag} fails"); continue
            R[tag].append(x)
    say(f"\n| {s.name}: VM of one test | wall ms | CPU ms | runs |\n|---|---|---|---|")
    for tag, v in R.items():
        if v: say(f"| {tag} | {st.median([w for x in v for w in x[0]]):.1f} | {st.median([c for x in v for c in x[1]]):.1f} | {sum(len(x[0]) for x in v)} |")
