#!/usr/bin/env python3
"""What `dart compile js|wasm` runs inside a web action, and what dartdev costs: the DartCompileWeb command line from
aquery, run once under strace (execve and chdir, with environments) in the execution root; then the `dart compile` exec
and the last exec of its chain (the compiler itself) replayed with their own cwd and environment, REPS rounds in rotating
order, and the outputs of both compared.
dartdev.py WORKSPACE TARGET REPS"""
import ast, hashlib, json, os, re, shutil, statistics as st, subprocess, sys, time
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
outs = [f"{root}/{path(arts[o]['pathFragmentId'])}" for o in a.get("outputIds", [])]
for p in outs:
    if os.path.exists(p): os.chmod(p, 0o755)
    os.chmod(os.path.dirname(p), 0o755)
log = f"{T}/dartdev.strace"
subprocess.run(["strace", "-f", "-v", "-ttt", "-s", "8192", "-e", "trace=execve,chdir,exit_group", "-o", log, *argv], cwd=root,
               env={**env, "PATH": "/usr/bin:/bin"}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
cwd, execs, t0 = {}, [], None
for line in open(log):
    m = re.match(r"(\d+) +(\d+\.\d+) (execve|chdir|exit_group)\((.*)", line)
    if not m or "= -1" in line or "resumed" in line: continue
    pid, t = m[1], float(m[2]); t0 = t0 or t
    if m[3] == "chdir": cwd[pid] = ast.literal_eval(m[4].split(")")[0]); continue
    if m[3] == "exit_group": say(f"    {1000*(t-t0):7.1f} ms  exit  {pid}"); continue
    try:
        body = re.sub(r" <unfinished \.\.\.>$", "", m[4].strip()); body = body.rsplit(")", 1)[0] if body.rstrip().endswith(")") or " = " in body else body
        exe, rest = body.split(", ", 1)
        av, ev = re.match(r"(\[.*?\]), (\[.*\])", rest, re.S).groups()
        av, ev = ast.literal_eval(av), ast.literal_eval(ev)
    except Exception as x:
        say(f"    (unparsed exec line: {line[:160]!r}: {x})"); continue
    execs.append((pid, ast.literal_eval(exe), av, dict(x.split("=", 1) for x in ev), cwd.get(pid)))
    say(f"    {1000*(t-t0):7.1f} ms  exec  {pid} {' '.join(x.rsplit('/', 1)[-1] if x.startswith('/') else x for x in av[:4])} ... ({len(av)} args)")
comp = [e for e in execs if len(e[2]) > 1 and e[2][1] == "compile"]
if not comp: sys.exit("no `dart compile` exec found")
first, last = comp[0], execs[-1]
say(f"`dart compile` exec: {first[1]} cwd {first[4]}\nlast exec: {last[1]} cwd {last[4]}\n  args: {' '.join(last[2][1:])[:1500]}")
if last is first: say("dartdev runs the compiler in its own process: nothing to replay"); sys.exit(0)
def output_of(av):
    for i, x in enumerate(av):
        if x in ("-o", "--output") and i + 1 < len(av): return av[i + 1]
        if x.startswith("--output=") or x.startswith("-o="): return x.split("=", 1)[1]
        if x.startswith("-o") and len(x) > 2: return x[2:]
out = output_of(first[2])
say(f"output named in `dart compile`: {out}")
def once(e):
    home = f"{T}/dd-home"; shutil.rmtree(home, ignore_errors=True); os.makedirs(home)
    ev = {**e[3], **{k: home for k in ("HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME") if k in e[3]}}
    t = time.perf_counter(); p = subprocess.run([e[1], *e[2][1:]], cwd=e[4] or root, env=ev, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    w = (time.perf_counter() - t) * 1000
    if p.returncode: sys.exit(f"exit {p.returncode}: " + p.stdout.decode(errors="replace")[-3000:])
    return w
R = {"dart compile": [], "compiler direct": []}; digest = {}
for i in range(reps + 1):
    for name, e in ((("dart compile", first), ("compiler direct", last)) if i % 2 else (("compiler direct", last), ("dart compile", first))):
        w = once(e)
        if i: R[name].append(w)
        if i == 1:
            base = os.path.join(first[4] or root, out) if out and not out.startswith("/") else out
            digest[name] = {os.path.basename(f): hashlib.sha256(open(f, "rb").read()).hexdigest()[:16]
                            for f in sorted(x for x in (os.path.dirname(base) and [os.path.join(os.path.dirname(base), y) for y in os.listdir(os.path.dirname(base))]) if os.path.basename(x).startswith(os.path.basename(base)) and os.path.isfile(x))} if base else {}
d = [a - b for a, b in zip(R["dart compile"], R["compiler direct"])]
say(f"\n| {target} | median ms | IQR |\n|---|---|---|")
for k, v in R.items():
    q = st.quantiles(v, n=4); say(f"| {k} | {st.median(v):.1f} | {q[2]-q[0]:.1f} |")
say(f"| dartdev's share (pairs) | {st.median(d):.1f} | direct faster in {sum(x > 0 for x in d)}/{len(d)} |")
say(f"outputs: {'identical' if digest.get('dart compile') == digest.get('compiler direct') else 'DIFFER'} {digest}")
