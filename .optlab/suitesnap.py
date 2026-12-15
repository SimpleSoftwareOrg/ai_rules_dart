#!/usr/bin/env python3
"""How much of a package:test test is the suite isolate's start, and what a compiled suite would save (a ceiling).
suitesnap.py REPS NAME=WORKSPACE:SCRIPT ...   SCRIPT: `bazel run --script_path` of the test.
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
        for tag, extra in (("B snapshot, --compile_all", ["--compile_all"]), ("C snapshot, plain run", [])):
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
# what the suite isolate compiles, from the VM's timeline
for s in arms:
    for tag, argv in s.variants.items():
        f = f"{OUT}/timeline-{s.name}-{tag[0]}.json"
        subprocess.run([argv[0], "--timeline_recorder=file:" + f, "--timeline_streams=Compiler,Isolate"] + argv[1:], env=s.vmenv, cwd=s.cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            ev = json.load(open(f)); ev = ev["traceEvents"] if isinstance(ev, dict) else ev
            comp = [e for e in ev if e.get("name", "").startswith(("CompileFunction", "CompileUnoptimized", "Compile"))]
            dur = sum(e.get("dur", 0) for e in comp if e.get("ph") == "X") / 1000
            say(f"{s.name} {tag}: {len(comp)} compile events, {dur:.0f} ms in complete ones")
        except Exception as e:
            say(f"{s.name} {tag}: no timeline ({e})")
