#!/usr/bin/env python3
"""Takes one DartFix action apart outside Bazel (lane L2): where does its time go?

fixparts.py EXECLOG EXECROOT LABEL ROUNDS
  From the execution log: the action of LABEL, its `dart`, scratch copy and eligible list. The scratch copy (already fixed)
  is copied once more and its own files are put back from the workspace (EXECROOT/../../../.. is not it: the workspace is
  the cwd), so `dart fix --dry-run` has the same work as the action had. Variants, alternating, ROUNDS each:
    full_fresh  dart fix --dry-run <copy>             with a fresh HOME (as fix_runner does: withPrivateHome)
    full_warm   the same with one HOME kept between runs (the analysis server's cache under it stays warm)
    own_fresh   dart fix --dry-run <copy>/<dir of the own files>, fresh HOME (fixown)
    help        dart fix --help, fresh HOME (dartdev start-up)
    version     dart --version (VM start-up)
"""
import json, os, re, shutil, statistics as st, subprocess, sys, tempfile, time
log, er, label, rounds = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
def spawns(path):
    s = open(path).read(); dec = json.JSONDecoder(); i = 0
    while True:
        while i < len(s) and s[i].isspace(): i += 1
        if i >= len(s): return
        o, i = dec.raw_decode(s, i); yield o
def secs(d): return float(d[:-1]) if isinstance(d, str) and d.endswith("s") else 0.0
fix = [s for s in spawns(log) if s.get("mnemonic") == "DartFix"]
sp = next(s for s in fix if (s.get("targetLabel") or "").split(":")[0] == label)
args = sp["commandArgs"]; a = lambda k: args[args.index(k) + 1]
dart = os.path.join(er, args[0]); scratch = os.path.join(er, a("--scratch")); eligible = os.path.join(er, a("--eligible"))
walls = sorted(secs((s.get("metrics") or {}).get("totalTime")) for s in fix if re.match(r"//l49/", s.get("targetLabel") or ""))
print(f"action of {label}: {secs((sp.get('metrics') or {}).get('totalTime')):.2f} s; DartFix of l49 in this log: median {st.median(walls):.2f} s over {len(walls)}")
print("command:", " ".join(x if len(x) < 90 else x[:87] + "..." for x in args[:14]))
tmp = tempfile.mkdtemp(prefix="fixparts."); copy = os.path.join(tmp, "s")
shutil.copytree(scratch, copy, symlinks=False, copy_function=shutil.copyfile)
own = [l.split("\t") for l in open(eligible).read().splitlines() if l.strip()]
for staged, ws_path in own: shutil.copyfile(os.path.join(os.getcwd(), ws_path), os.path.join(copy, staged))
nfiles = sum(len(f) for _, _, f in os.walk(copy))
owndir = os.path.commonpath([os.path.dirname(s) for s, _ in own])
print(f"copy: {nfiles} files; own: {[s for s, _ in own]}; own dir {owndir}")
warm = tempfile.mkdtemp(prefix="warm."); warm2 = tempfile.mkdtemp(prefix="warm2.")
def env(home): return dict(os.environ, HOME=home, LOCALAPPDATA=home, APPDATA=home, XDG_CONFIG_HOME=home, XDG_CACHE_HOME=home, XDG_DATA_HOME=home, XDG_STATE_HOME=home)
def run(cmd, home):
    t = time.perf_counter(); r = subprocess.run(cmd, env=env(home), capture_output=True, text=True); w = time.perf_counter() - t
    return w, r
V = {"full_fresh": ([dart, "fix", "--dry-run", copy], None), "full_warm": ([dart, "fix", "--dry-run", copy], warm),
     "own_fresh": ([dart, "fix", "--dry-run", os.path.join(copy, owndir)], None), "own_warm": ([dart, "fix", "--dry-run", os.path.join(copy, owndir)], warm2)}
w0, r0 = run(V["full_warm"][0], warm); print(f"warm-up of the warm home: {w0:.2f} s, rc {r0.returncode}")
w0, r0 = run(V["own_warm"][0], warm2); print(f"warm-up of the second warm home: {w0:.2f} s, rc {r0.returncode}")
S = {k: [] for k in V}; last = {}
names = list(V)
for i in range(rounds):
    for k in (names if i % 2 == 0 else names[::-1]):
        cmd, home = V[k]; h = home or tempfile.mkdtemp(prefix="home.")
        w, r = run(cmd, h); S[k].append(w); last[k] = r
        if not home: shutil.rmtree(h, ignore_errors=True)
    print(i, {k: round(v[-1], 2) for k, v in S.items()}, flush=True)
rows = [f"### fixparts: {label}, {rounds} alternating rounds", "", "| variant | median s | min | max | rc | last line of output |", "|---|---|---|---|---|---|"]
for k, v in S.items():
    out = (last[k].stdout.strip().splitlines() or [""])[-1][:100]
    rows.append(f"| {k} | {st.median(v):.2f} | {min(v):.2f} | {max(v):.2f} | {last[k].returncode} | {out} |")
d = [b - a for a, b in zip(S["full_fresh"], S["own_fresh"])]
rows.append(f"\nown_fresh - full_fresh per round: {', '.join(f'{x:+.2f}' for x in d)} s (faster in {sum(x < 0 for x in d)}/{len(d)})")
d = [b - a for a, b in zip(S["own_fresh"], S["own_warm"])]
rows.append(f"own_warm - own_fresh per round: {', '.join(f'{x:+.2f}' for x in d)} s (faster in {sum(x < 0 for x in d)}/{len(d)})")
d = [b - a for a, b in zip(S["full_fresh"], S["full_warm"])]
rows.append(f"full_warm - full_fresh per round: {', '.join(f'{x:+.2f}' for x in d)} s (faster in {sum(x < 0 for x in d)}/{len(d)})")
for k in ("full_fresh", "own_fresh"): rows.append(f"\n{k} output:\n```\n{last[k].stdout[-1200:]}\n{last[k].stderr[-600:]}\n```")
t = "\n".join(rows) + "\n"; print(t)
if os.environ.get("GITHUB_STEP_SUMMARY"): open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
