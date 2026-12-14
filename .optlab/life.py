#!/usr/bin/env python3
"""Phases of one dart_test outside Bazel. life.py REPS ARM=WORKSPACE:TARGET[:SCRIPT] ... ; SCRIPT is `bazel run --script_path` of the test."""
import json, math, os, re, resource, shutil, statistics as st, subprocess, sys, time
T = os.environ["RUNNER_TEMP"]; OUT = os.environ["GITHUB_WORKSPACE"] + "/optlab-out"; reps = int(sys.argv[1])
def say(t): print(t, flush=True); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
def run(argv, env, cwd, ok=(0,)):
    u = resource.getrusage(resource.RUSAGE_CHILDREN); t = time.perf_counter()
    r = subprocess.run(argv, env=env, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL); w = time.perf_counter() - t
    v = resource.getrusage(resource.RUSAGE_CHILDREN)
    if r.returncode not in ok: sys.exit(f"life: {argv[:3]} ended with {r.returncode}: " + r.stdout.decode(errors="replace")[-3000:])
    return w, v.ru_utime + v.ru_stime - u.ru_utime - u.ru_stime
class Arm:
    def __init__(s, name, ws, script):
        s.name = name; text = open(script).read(); env = dict(re.findall(r"\b(RULES_DART_\w+)=('[^']*'|[^\s'\\]*)", text)); env = {k: v.strip("'") for k, v in env.items()}
        rf = re.search(r"RUNFILES_DIR=('[^']*'|\S+)", text)[1].strip("'"); binary = re.search(r"TEST_BINARY=('[^']*'|\S+)", text)[1].strip("'")
        root = subprocess.run(["bazel", "info", "execution_root"], cwd=ws, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout.decode().strip()
        rf = rf if rf.startswith("/") else root + "/" + rf; s.rf = f"{T}/life-{name}.runfiles"; shutil.rmtree(s.rf, ignore_errors=True); subprocess.run(["cp", "-a", rf, s.rf], check=True)
        for m in (s.rf + "/MANIFEST", s.rf + "/_repo_mapping.manifest"):
            if os.path.lexists(m): os.remove(m)
        # links of the tree may be relative to it
        s.cwd = s.rf + "/_main"; s.bin = s.cwd + "/" + binary; s.dart = s.rf + "/" + env["RULES_DART_DART"]; s.real = os.path.realpath(rf + "/" + env["RULES_DART_DART"]); s.root = root
        s.tmp = f"{T}/life-{name}-tmp"; s.env = {"PATH": "/usr/bin:/bin", "HOME": T, "TEST_TMPDIR": s.tmp, "TEST_SRCDIR": s.rf, "RUNFILES_DIR": s.rf, "TEST_WORKSPACE": "_main", "TEST_TIMEOUT": "300", "XML_OUTPUT_FILE": s.tmp + "/test.xml", **env}
        os.makedirs(s.tmp, exist_ok=True); s.use(None); run([s.bin], s.env, s.cwd)
        # what the launcher starts, and the kernel it hands over
        shim = f"{T}/shim-{name}"; keep = f"{T}/life-{name}-pre"; shutil.rmtree(keep, ignore_errors=True)
        open(shim, "w").write(f"""#!/bin/bash
printf '%s\\0' "$@" > {T}/argv-{name}
for a in "$@"; do case "$a" in --precompiled=*) cp -aL "${{a#--precompiled=}}" {keep};; esac; done
echo '{{"type":"done"}}' > /dev/null
"""); os.chmod(shim, 0o755); s.use(shim); r = subprocess.run([s.bin], env=s.env, cwd=s.cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if not os.path.exists(f"{T}/argv-{name}"):
            print(f"the launcher did not start {s.dart} -> {os.readlink(s.dart)}; it ended with {r.returncode}:", r.stdout.decode(errors="replace")[-1500:], text[-3000:])
            subprocess.run(["strace", "-f", "-e", "trace=execve", s.bin], env=s.env, cwd=s.cwd); sys.exit(1)
        s.argv = [x for x in open(f"{T}/argv-{name}").read().split("\0")[:-1]]
        s.argv = ["--precompiled=" + keep if x.startswith("--precompiled=") else "--file-reporter=json:" + s.tmp + "/r.json" if x.startswith("--file-reporter") else x for x in s.argv]
        s.runner = next((x for x in s.argv if not x.startswith("-")), None)
        s.use(None)
        tot = 0
        for d, _, fs in os.walk(keep):
            for f in fs: tot += os.path.getsize(d + "/" + f)
        say(f"{name}: program files handed to the VM {tot / 1e6:.2f} MB; arguments: " + " ".join(os.path.basename(x) for x in s.argv)[:400])
        for k in ("RULES_DART_DILL", "RULES_DART_BASE_DILL", "RULES_DART_TEST_RUNNER"):
            if env.get(k): say(f"{name}: {k} {os.path.getsize(rf + '/' + env[k]) / 1e6:.2f} MB")
    def use(s, to):
        if os.path.lexists(s.dart): os.remove(s.dart)
        os.symlink(to or s.real, s.dart)
hello = f"{T}/hello.dart"; open(hello, "w").write("void main() {}\n")
arms = []
for a in sys.argv[2:]:
    n, v = a.split("=", 1); ws, script = v.rsplit(":", 1); arms.append(Arm(n, ws, script))
d0 = arms[0]; subprocess.run([d0.real, "compile", "kernel", hello, "-o", f"{T}/hello.dill"], check=True, stdout=subprocess.DEVNULL, env={**os.environ, "HOME": T})
P = {}
def add(k, r): P.setdefault(k, []).append(r)
clean = {"PATH": "/usr/bin:/bin", "HOME": T}
for i in range(reps + 1):
    if i == 1: P.clear()
    for s in (arms if i % 2 else arms[::-1]):
        n = s.name
        add(f"{n}: test-setup.sh around /bin/true", run([s.root + "/external/bazel_tools/tools/test/test-setup.sh", "/bin/true"], {**s.env, "RUNTEST_PRESERVE_CWD": "1"}, s.cwd))
        s.use("/bin/true"); add(f"{n}: launcher, the VM replaced by /bin/true", run([s.bin], s.env, s.cwd, ok=range(256))); s.use(None)
        add(f"{n}: the VM alone, whole test", run([s.real] + s.argv, {**s.env, "DART_TEST_CONFIG": s.tmp + "/none"}, s.cwd))
        if s.runner and s.runner.endswith((".jit", ".snapshot")): add(f"{n}: the VM, runner --help", run([s.real, s.runner, "--help"], clean, s.cwd, ok=range(256)))
        add(f"{n}: launcher and VM", run([s.bin], s.env, s.cwd))
    add("VM: empty main from a kernel", run([d0.real, f"{T}/hello.dill"], clean, T))
say(f"\n### phases of one test, {reps} repetitions\n\n| phase | wall ms, median | IQR | CPU ms, median |\n|---|---|---|---|")
for k, x in P.items():
    w = [a * 1000 for a, _ in x]; c = [b * 1000 for _, b in x]; q = st.quantiles(w, n=4); say(f"| {k} | {st.median(w):.1f} | {q[2] - q[0]:.1f} | {st.median(c):.1f} |")
json.dump(P, open(OUT + f"/life-{arms[0].name}.json", "w"))
for s in arms:
    f = f"{OUT}/timeline-{s.name}.json"
    run([s.real, "--timeline_recorder=file:" + f, "--timeline_streams=Compiler,Dart,Embedder,GC,Isolate,VM"] + s.argv, {**s.env, "DART_TEST_CONFIG": s.tmp + "/none"}, s.cwd)
    print(f, os.path.getsize(f))
    subprocess.run(["strace", "-f", "-tt", "-T", "-e", "trace=execve,openat,exit_group,munmap,futex", "-o", f"{OUT}/vm-{s.name}.strace", s.real] + s.argv, env={**s.env, "DART_TEST_CONFIG": s.tmp + "/none"}, cwd=s.cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
