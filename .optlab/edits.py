#!/usr/bin/env python3
"""Which lint, analysis and format actions an edit re-runs, and which of them write something new (lane L2).

edits.py WS NAME [EDIT...]
  WS: a gen_l1.py workspace made with --options --baseline, built once with the lint. FLAGS: the build flags.
  For each edit: hash every file under bazel-out/*/bin, apply the edit, build with an execution log, hash again.
  Per spawn of the build: mnemonic, whether any of its outputs changed, and which kinds of its inputs changed.
"""
import collections, glob, hashlib, json, os, re, subprocess, sys, time

ws, name = sys.argv[1], sys.argv[2]
L = len(glob.glob(f"{ws}/l*")); M = L // 2
X = f"l{M}/p{M}_3/lib/x.dart"; N = [0]

def text(rel): return open(f"{ws}/{rel}").read()
def put(rel, t): os.makedirs(os.path.dirname(f"{ws}/{rel}") or ws, exist_ok=True); open(f"{ws}/{rel}", "w").write(t)
def body(): N[0] += 1; put(X, re.sub(r"id \+ x( \+ \d+)?;", f"id + x + {N[0]};", text(X), count=1)); return [X]
def comment(): N[0] += 1; put(X, text(X) + f"// a comment {N[0]}\n"); return [X]
def doc():
    N[0] += 1; c = f"class Model{M}x3"; t = re.sub(r"/// A model \(\d+\)\.\n", "", text(X))
    put(X, t.replace(c, f"/// A model ({N[0]}).\n{c}", 1)); return [X]
def blank(): put(X, text(X).replace("(this.id);\n  final", "(this.id);\n\n  final", 1)); return [X]
def api(): N[0] += 1; put(X, text(X) + f"\nint optlabApi{N[0]}() => 1;\n"); return [X]
def added(): r = f"l{M}/p{M}_3/lib/src/added.dart"; put(r, "int added() => 1;\n"); return [r]
def options_comment(): put("analysis_options.yaml", text("analysis_options.yaml") + "# a comment\n"); return ["analysis_options.yaml"]
def lint_rule(): put("analysis_options.yaml", text("analysis_options.yaml") + "linter:\n  rules:\n    - avoid_print\n"); return ["analysis_options.yaml"]
def baseline(): N[0] += 1; put("analysis_baseline.json", json.dumps({f"l{M - 4}/p{M - 4}_0/lib/x.dart": {"avoid_print": N[0]}}) + "\n"); return ["analysis_baseline.json"]
def noop(): return []
def pkg_options_comment():
    p = f"l{M}/p{M}_3/analysis_options.yaml"; put(p, text(p) + "# a comment\n"); return [p]
def pkg_lint_rule():
    p = f"l{M}/p{M}_3/analysis_options.yaml"; put(p, text(p) + "linter:\n  rules:\n    - always_specify_types\n"); return [p]
def fn_oneline():  # the "mid-body" edit of life.py before its fix: the first one adds a public function
    N[0] += 1; put(X, text(X).split("\n// optlab\n")[0] + "\n// optlab\n" + f"int optlab() {{ return {N[0]}; }}\n"); return [X]
EDITS = dict(fn_oneline=fn_oneline, pkg_options_comment=pkg_options_comment, pkg_lint_rule=pkg_lint_rule, noop=noop, body=body, comment=comment, doc=doc, blank=blank, api=api, added=added, options_comment=options_comment,
             lint_rule=lint_rule, baseline=baseline)

def snapshot():
    out = os.path.realpath(f"{ws}/bazel-out"); h = {}
    for b in glob.glob(f"{out}/*/bin"):
        for d, _, fs in os.walk(b):
            for f in fs:
                p = os.path.join(d, f)
                if os.path.islink(p) or not os.path.isfile(p): continue
                h["bazel-out/" + os.path.relpath(p, out)] = hashlib.sha256(open(p, "rb").read()).hexdigest()
    return h

def spawns(path):
    s = open(path).read(); dec = json.JSONDecoder(); i = 0
    while True:
        while i < len(s) and s[i].isspace(): i += 1
        if i >= len(s): return
        o, i = dec.raw_decode(s, i); yield o

def kind(p):
    b = os.path.basename(p)
    if b == "analysis_options.yaml": return "options"
    if b == "analysis_baseline.json": return "baseline"
    if b.endswith(".baseline.json"): return "baseline slice"
    if b.endswith(".sum"): return "summary"
    if b.endswith(".summary.digest"): return "summary digest"
    if b.endswith(".dart"): return "own source" if not p.startswith("bazel-out") else "staged/generated .dart"
    if p.startswith("bazel-out"): return "other output: " + b.split(".")[-1]
    return "other source"

rows = [f"### {name}: actions an edit re-runs (spawns in the execution log), workspace of {L} layers, edits in l{M}/p{M}_3", "",
        "| edit | wall s | mnemonic | ran | output changed | output the same | changed inputs of those that wrote the same |", "|---|---|---|---|---|---|---|"]
for e in sys.argv[3:]:
    before = snapshot(); changed_src = EDITS[e](); log = f"{ws}/.exec-{e}.json"
    t = time.perf_counter()
    r = subprocess.run(["bazel", "--host_jvm_args=-Xmx2500m", "build", "-k", "--noshow_progress", f"--execution_log_json_file={log}", "--execution_log_sort=false",
                        *os.environ.get("FLAGS", "").split(), "//..."], cwd=ws, capture_output=True, text=True)
    wall = time.perf_counter() - t
    if r.returncode: print(f"{e}: build failed\n" + r.stderr[-3000:])
    after = snapshot(); changed = set(changed_src) | {p for p, d in after.items() if before.get(p) != d}
    by = collections.defaultdict(lambda: [0, 0, 0, collections.Counter()])
    for sp in spawns(log):
        m = sp.get("mnemonic", "?"); outs = [o["path"] for o in sp.get("actualOutputs", [])]; b = by[m]; b[0] += 1
        if sp.get("cacheHit") or "cache hit" in sp.get("runner", ""): m2 = by[m + " (cache hit)"]; m2[0] += 1; b[0] -= 1; continue
        if any(o in changed for o in outs if o in after or o in before): b[1] += 1
        else:
            b[2] += 1
            ks = sorted({kind(i["path"]) for i in sp.get("inputs", []) if i["path"] in changed})
            b[3][" + ".join(ks) or "none seen"] += 1
    first = True
    for m, (n, c, s, why) in sorted(by.items(), key=lambda x: -x[1][0]):
        rows.append(f"| {e if first else ''} | {f'{wall:.2f}' if first else ''} | {m} | {n} | {c} | {s} | {'; '.join(f'{k}: {v}' for k, v in why.most_common())} |"); first = False
    if first: rows.append(f"| {e} | {wall:.2f} | (nothing ran) | 0 | | | |")
    print("\n".join(rows[-len(by) or -1:]), flush=True)
t = "\n".join(rows) + "\n"; print(t)
open(os.environ.get("GITHUB_STEP_SUMMARY", "/dev/null"), "a").write(t + "\n")
