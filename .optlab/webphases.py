#!/usr/bin/env python3
"""Phases of the web compile runner before `dart compile`, outside Bazel: the DartCompileWeb command line from aquery, run in
the execution root REPS times with RULES_DART_LAB_TIMING, then with the directive scan skipped, then with the compile skipped.
webphases.py WORKSPACE TARGET REPS"""
import json, os, re, statistics as st, subprocess, sys, time, collections
ws, target, reps = sys.argv[1], sys.argv[2], int(sys.argv[3])
T = os.environ["RUNNER_TEMP"]
def say(t): print(t, flush=True); open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
run = lambda *a: subprocess.run(a, cwd=ws, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout
root = run("bazel", "info", "execution_root").decode().strip()
acts = json.loads(run("bazel", "aquery", "--output=jsonproto", "--include_param_files", f"mnemonic(DartCompileWeb, {target})"))
frag = {f["id"]: f for f in acts.get("pathFragments", [])}; arts = {a["id"]: a for a in acts.get("artifacts", [])}
def path(i):
    f = frag[i]; return (path(f["parentId"]) + "/" if "parentId" in f else "") + f["label"]
a = acts["actions"][0]; argv = a["arguments"]; env = {e["key"]: e.get("value", "") for e in a.get("environmentVariables", [])}
for o in a.get("outputIds", []):
    p = f"{root}/{path(arts[o]['pathFragmentId'])}"
    if os.path.exists(p): os.chmod(p, 0o755)
    os.chmod(os.path.dirname(p), 0o755)
proj = next((x.split("=", 1)[1] for x in argv if x.startswith("--project=")), None)
if proj is None and "--project" in argv: proj = argv[argv.index("--project") + 1]
say(f"\n## {target}: {' '.join(x.rsplit('/', 1)[-1] for x in argv[:3])} ... ({len(argv)} arguments), project {proj}")
if proj:
    n = collections.Counter()
    for d, _, fs in os.walk(f"{root}/{proj}"):
        for f in fs: n[os.path.splitext(f)[1]] += 1
    say(f"files in the staged project: {dict(n.most_common(8))}")
timing = f"{T}/webtiming.txt"
def once(extra):
    if os.path.exists(timing): os.remove(timing)
    t = time.perf_counter()
    p = subprocess.run(argv, cwd=root, env={**env, "PATH": "/usr/bin:/bin", "RULES_DART_LAB_TIMING": timing, **extra}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    w = (time.perf_counter() - t) * 1000
    if p.returncode: sys.exit(f"exit {p.returncode}: " + p.stdout.decode(errors="replace")[-2000:])
    lines = open(timing).read().splitlines() if os.path.exists(timing) else []
    return w, lines
modes = {"whole action": {}, "no compile": {"RULES_DART_LAB_SKIP_COMPILE": "1"}, "no compile, no directive scan": {"RULES_DART_LAB_SKIP_COMPILE": "1", "RULES_DART_LAB_SKIP_DIRECTIVES": "1"}}
R = {m: [] for m in modes}; PH = collections.defaultdict(list); first = {}
for i in range(reps + 1):
    for m, extra in (modes.items() if i % 2 else list(modes.items())[::-1]):
        w, lines = once(extra)
        if i == 0: first[m] = lines; continue
        R[m].append(w)
        for l in lines:
            for k, v in re.findall(r"(\w+)(?:\([^)]*\))?=([\d.]+)", l): PH[f"{m}: {k}"].append(float(v))
for m, l in first.items(): say(f"{m}, first run: " + " / ".join(l))
say(f"\n| {target} | median ms | IQR |\n|---|---|---|")
for k, x in list(R.items()) + list(PH.items()):
    q = st.quantiles(x, n=4) if len(x) > 1 else [0, 0, 0]; say(f"| {k} | {st.median(x):.1f} | {q[2]-q[0]:.1f} |")
d = argv[0]
for cmd in (["compile", "js", "--help", "--verbose"], ["compile", "wasm", "--help", "--verbose"]):
    sdk_dart = next((x.split("=", 1)[1] for x in argv if x.startswith("--dart=")), None) or (argv[argv.index("--dart") + 1] if "--dart" in argv else None)
    if not sdk_dart: break
    out = subprocess.run([f"{root}/{sdk_dart}" if not sdk_dart.startswith("/") else sdk_dart] + cmd, cwd=T, env={"PATH": "/usr/bin:/bin", "HOME": T}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout.decode(errors="replace")
    say(f"`dart {' '.join(cmd[:2])} --help` lines about deps: " + " / ".join(l.strip() for l in out.splitlines() if re.search(r"dep", l, re.I))[:600])
