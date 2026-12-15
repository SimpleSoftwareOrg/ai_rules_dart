#!/usr/bin/env python3
"""pm.py WS BZL [BUILD FLAGS...]: Bazel's path mapping (--experimental_output_paths=strip) on the Dart actions, without a rule change.

--modify_execution_info adds supports-path-mapping to every mnemonic that starts with Dart. A round builds //... with --keep_going;
a mnemonic with a failing spawn is left out of the next round, until a round is green (at most 4). Then, with that set and one disk
cache: fastbuild, then -c opt and -c dbg; per mnemonic how many spawns were disk-cache hits, and which outputs
differ from a build without path mapping (control, first)."""
import collections, json, os, re, subprocess, sys, time
sys.path.insert(0, os.path.dirname(__file__)); from keys import spawns, norm  # noqa: E402
ws, bzl = sys.argv[1:3]; extra = sys.argv[3:]; os.chdir(ws)
out = os.environ["OUT"]; tmp = os.environ["RUNNER_TEMP"]; tag0 = os.environ.get("PM_TAG", ""); dc = os.path.join(tmp, f"pm-cache{tag0}"); summ = open(os.environ["GITHUB_STEP_SUMMARY"], "a")
def say(s): print(s, flush=True); summ.write(s + "\n"); summ.flush()
def regex(left_out): return "^(?!(" + "|".join(sorted(left_out)) + ")$)Dart.*$" if left_out else "^Dart.*$"
# Failures that leave no failed spawn in the log (a spawn that no strategy can run, a worker that dies): the
# progress message of the ERROR line names the action.
MSG = [("Publishing Dart outline", "DartOutlineStable"), ("Compiling Dart kernel module", "DartKernel"), ("Analyzing Dart sources", "DartAnalyze"),
       ("Summarizing Dart library", "DartAnalyzerSummary"), ("Checking Dart imports", "DartImportCheck"), ("for dart:mirrors", "DartLinkCheck"),
       ("module compiler snapshot", "DartModuleCompilerSnapshot"), ("module compiler [for tool]", "DartModuleCompilerKernel"),
       ("Compiling the Dart", "DartModuleCompilerKernel"), ("Linking", "DartKernelLink"), ("SDK summary", "DartAnalyzerSdkSummary")]
def from_errors(r):
    bad = collections.Counter()
    for l in r.stderr.splitlines():
        if not l.startswith("ERROR:") or " failed" not in l: continue
        for k, m in MSG:
            if k in l: bad[m] += 1; break
        else: bad["?" + l[l.find(": ", 7) + 2:][:60]] += 1
    return bad
def build(tag, flags):
    tag = tag0 + tag; log = os.path.join(out, f"pm-{tag}.json"); t = time.time()
    r = subprocess.run([bzl, "build", "--keep_going", "--noshow_progress", f"--execution_log_json_file={log}", f"--disk_cache={dc}", *extra, *flags, "//..."], capture_output=True, text=True)
    open(os.path.join(out, f"pm-{tag}.log"), "w").write(r.stderr)
    s = [norm(e) for e in spawns(log)] if os.path.exists(log) else []
    p = re.findall(r"INFO: (\d+ process.*)", r.stderr)
    say(f"- {tag}: exit {r.returncode}, {time.time() - t:.1f} s, {p[-1] if p else 'no process line'}")
    return r, s
def table(s):
    c = collections.defaultdict(collections.Counter)
    for x in s:
        if not x["m"].startswith("Dart"): continue
        mapped = any("bazel-out/cfg/" in a for a in x["args"]) or any(p.startswith("bazel-out/cfg/") for p in x["ins"])
        c[x["m"]]["spawns"] += 1; c[x["m"]]["hit"] += x["hit"]; c[x["m"]]["mapped"] += mapped; c[x["m"]]["failed"] += (x["exit"] not in (0, None) or x["status"] not in ("", "SUCCESS"))
    return c
def show(title, c):
    say(f"\n{title}\n\n| mnemonic | spawns | disk-cache hits | args or inputs under bazel-out/cfg | failed |\n|---|---|---|---|---|")
    for m in sorted(c, key=lambda m: -c[m]["spawns"]): say(f"| {m} | {c[m]['spawns']} | {c[m]['hit']} | {c[m]['mapped']} | {c[m]['failed']} |")
def errors(r, n=40):
    lines = [l for l in r.stderr.splitlines() if l.startswith("ERROR") or "rror:" in l or "Exception" in l or "No such file" in l]
    return "\n".join(l[:400] for l in lines[:n])

_, control = build("control", [])
ctl = {p: h for x in control for p, h in x["outs"].items()}
left_out = set(); final = None
for rnd in range(1, 7):
    rx = regex(left_out); flags = ["--experimental_output_paths=strip", f"--modify_execution_info={rx}=+supports-path-mapping"]
    r, s = build(f"round{rnd}", flags); last = s; c = table(s); show(f"round {rnd}, path mapping for `{rx}`", c)
    bad = {m for m in c if c[m]["failed"]}
    if r.returncode != 0:
        fe = from_errors(r); say(f"failing actions by their ERROR lines: {dict(fe)}"); bad |= {m for m in fe if not m.startswith("?")}
        say("```\n" + errors(r, 12) + "\n```")
    if r.returncode == 0: final = flags; break
    if not bad - left_out:
        say(f"round {rnd} failed without a failing Dart spawn (analysis or another mnemonic): stop"); break
    left_out |= bad
if final is None: say("no green round"); sys.exit(1)
# Outputs against the control build: the same path must have the same bytes (the unused-input lists name mapped paths, so they differ).
s = last
diff = collections.defaultdict(collections.Counter)
for x in s:
    for p, h in x["outs"].items():
        if p in ctl: diff[x["m"]]["same" if ctl[p] == h else "other"] += 1
        if p in ctl and ctl[p] != h and diff[x["m"]]["shown"] < 3 and not p.endswith(".unused_inputs"): diff[x["m"]]["shown"] += 1; say(f"  - differs from control: {x['m']} {p}")
say("outputs against control: " + ", ".join(f"{m} {dict(c)}" for m, c in sorted(diff.items())))
for mode in ("opt", "dbg"):
    _, s = build(f"c-{mode}", final + ["-c", mode]); show(f"-c {mode} after fastbuild, same disk cache, mapping for `{final[1]}`", table(s))
say("baseline without path mapping: every spawn of the switch runs again (E14: 2,554 of 2,554 at 400 libraries)")
