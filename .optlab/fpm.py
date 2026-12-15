#!/usr/bin/env python3
"""fpm.py WS BZL TESTS...: path mapping (--experimental_output_paths=strip) for a Flutter workspace's actions.

1. Which mnemonics break: rounds of `build --keep_going //app:app TESTS` with supports-path-mapping on ^(Dart|Flutter).*$ minus the
   mnemonics that failed in an earlier round, until one is green (at most 6).
2. FPM=none|mapped (mapped reads the set the rounds wrote): test TESTS -> build //app:app -> build -c opt --profile //app:app in one
   fresh workspace with one empty disk cache; per mnemonic of each step: spawns and disk-cache hits, and its wall."""
import collections, os, re, subprocess, sys, time
sys.path.insert(0, os.path.dirname(__file__)); from keys import spawns, norm  # noqa: E402
ws, bzl = sys.argv[1:3]; tests = sys.argv[3:]; os.chdir(ws)
out = os.environ["OUT"]; tmp = os.environ["RUNNER_TEMP"]; summ = open(os.environ["GITHUB_STEP_SUMMARY"], "a")
def say(s): print(s, flush=True); summ.write(s + "\n"); summ.flush()
MSG = [("Publishing", "DartOutlineStable"), ("Compiling Dart kernel module", "DartKernel"), ("Compiling Flutter kernel", "FlutterKernelCompile"),
       ("Checking Dart imports", "DartImportCheck"), ("Linking", "DartKernelLink"), ("for dart:mirrors", "DartLinkCheck")]
def run(tag, cmd, flags, cache):
    log = os.path.join(out, f"fpm-{tag}.json"); t = time.time()
    r = subprocess.run([bzl, *cmd[:1], "--keep_going", "--noshow_progress", f"--execution_log_json_file={log}", f"--disk_cache={cache}", *flags, *cmd[1:]], capture_output=True, text=True)
    w = time.time() - t; open(os.path.join(out, f"fpm-{tag}.log"), "w").write(r.stderr)
    s = [norm(e) for e in spawns(log)] if os.path.exists(log) else []
    p = re.findall(r"INFO: (\d+ process.*)", r.stderr)
    say(f"- {tag}: exit {r.returncode}, {w:.1f} s, {p[-1] if p else 'no process line'}")
    return r, s, w
def table(s):
    c = collections.defaultdict(collections.Counter)
    for x in s:
        mapped = any("bazel-out/cfg/" in a for a in x["args"]) or any(p.startswith("bazel-out/cfg/") for p in x["ins"])
        c[x["m"]]["spawns"] += 1; c[x["m"]]["hit"] += x["hit"]; c[x["m"]]["mapped"] += mapped
        c[x["m"]]["failed"] += (x["exit"] not in (0, None) or x["status"] not in ("", "SUCCESS"))
    return c
def show(title, c, only_dart=False):
    say(f"\n{title}\n\n| mnemonic | spawns | disk-cache hits | mapped | failed |\n|---|---|---|---|---|")
    for m in sorted(c, key=lambda m: -c[m]["spawns"]):
        say(f"| {m} | {c[m]['spawns']} | {c[m]['hit']} | {c[m]['mapped']} | {c[m]['failed']} |")
def failing(r):
    bad = collections.Counter()
    for l in r.stderr.splitlines():
        if not l.startswith("ERROR:") or " failed" not in l: continue
        for k, m in MSG:
            if k in l: bad[m] += 1; break
        else: bad["?" + l[l.find(": ", 7) + 2:][:70]] += 1
    return bad
def flags_for(left):
    rx = "^(?!(" + "|".join(sorted(left)) + ")$)(Dart|Flutter).*$" if left else "^(Dart|Flutter).*$"
    return ["--experimental_output_paths=strip", f"--modify_execution_info={rx}=+supports-path-mapping"]

mode = os.environ.get("FPM", "rounds")
if mode == "rounds":
    target = ["build", "//app:app", *tests]
    left = {"DartOutlineStable"}  # no-sandbox: path mapping needs a sandbox (#853)
    final = None
    for rnd in range(1, 7):
        f = flags_for(left); r, s, _ = run(f"round{rnd}", target, f, os.path.join(tmp, "fpm-dc-rounds"))
        c = table(s); show(f"round {rnd}: mapping for {f[1]}", c)
        bad = {m for m in c if c[m]["failed"]} | {m for m in failing(r) if not m.startswith("?")}
        if r.returncode == 0: final = f; break
        say(f"failing: {dict(failing(r))}\n```\n" + "\n".join(l[:300] for l in r.stderr.splitlines() if l.startswith("ERROR"))[:3000] + "\n```")
        if not bad - left: say("no new failing mnemonic: stop"); break
        left |= bad
    if final is None: say("no green round"); sys.exit(1)
    say(f"mapped set: {final[1]}; left out: {sorted(left)}")
    open(os.path.join(out, "fpm-flags.txt"), "w").write("\n".join(final) + "\n")
else:  # FPM=none or mapped: test -> debug app -> profile app, one fresh disk cache, hits of each step
    f = [] if mode == "none" else open(os.path.join(out, "fpm-flags.txt")).read().split()
    cache = os.path.join(tmp, f"fpm-dc-{mode}")
    for i, cmd in enumerate((["test", *tests], ["build", "//app:app"], ["build", "-c", "opt", "--@rules_flutter//flutter:profile", "//app:app"])):
        _, s, w = run(f"{mode}-{i}", cmd, f, cache)
        show(f"{mode}, step {i + 1} ({' '.join(cmd[:1] + cmd[-1:])}, {w:.1f} s): what it ran or took from the disk cache", table(s))
