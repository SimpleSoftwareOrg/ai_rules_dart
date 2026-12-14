#!/usr/bin/env python3
"""Which actions each everyday edit reruns, and which of them wrote anything new.

edits.py ARM WORKSPACE BZL [--lint] [--only a,b] [BUILD FLAGS...]: the workspace comes from gen.py --files 3 --tests N --bin.
Each edit starts from a clean state, is built once with an execution log, and is undone (built again, untimed).
"had to" = the action wrote at least one output with another digest than the last build of that path did. TestRunner counts as had to."""
import collections, json, os, re, subprocess, sys, time
arm, ws, bzl = sys.argv[1:4]; rest = sys.argv[4:]
lint = "--lint" in rest; only = next((rest[i + 1].split(",") for i, a in enumerate(rest) if a == "--only"), None)
os.chdir(ws); out = os.environ["OUT"]; log = os.path.join(os.environ["RUNNER_TEMP"], "exec.json")
X = ["--aspects=@rules_dart//dart:analyze.bzl%dart_analyze", "--output_groups=+dart_analyze"] if lint else []
known = {}; L = "l0/p0_0"; rows = []
def key(p, loose): return re.sub(r"^bazel-out/[^/]*?-(fastbuild|opt|dbg)(?!-exec)", "bazel-out/MODE", p) if loose else p
def build(flags=(), loose=False, targets=("//...",)):
    if os.path.exists(log): os.remove(log)
    t = time.time(); r = subprocess.run([bzl, "test", "--noshow_progress", "--test_output=errors", f"--execution_log_json_file={log}", *X, *flags, "--", *targets], capture_output=True, text=True); w = time.time() - t
    if r.returncode: print(r.stdout[-3000:], r.stderr[-9000:]); raise SystemExit(f"build failed with {r.returncode}")
    text = open(log).read(); dec = json.JSONDecoder(); i = 0; ran = collections.Counter(); had = collections.Counter(); idle = collections.defaultdict(list)
    while True:
        while i < len(text) and text[i] in " \n\r\t": i += 1
        if i >= len(text): break
        e, i = dec.raw_decode(text, i); m = e.get("mnemonic", "?"); ran[m] += 1; new = False; changed = []
        for o in e.get("actualOutputs", []):
            k = key(o["path"], loose); h = o.get("digest", {}).get("hash", "")
            if known.get(k) != h: new = True; changed.append(o["path"])
            known[k] = h
            if loose: known[o["path"]] = h
        if new or m == "TestRunner": had[m] += 1
        else: idle[m].append(e.get("targetLabel", "?"))
    a = re.search(r"Analyzed.*?\((.*?)\)", r.stderr); p = re.search(r"INFO: (\d+ process.*)", r.stderr)
    return w, ran, had, idle, (a.group(1) if a else ""), (p.group(1) if p else "")
def rd(p): return open(p).read()
def wr(p, t): os.makedirs(os.path.dirname(p) or ".", exist_ok=True); open(p, "w").write(t)
X0 = L + "/lib/x.dart"
def sub(p, a, b):
    s = rd(p); assert a in s, (p, a); return {p: s.replace(a, b, 1)}
# The const the neighbours fold, an unused one, and two libraries outside the graph that an edit can bring in.
wr(X0, rd(X0) + "\nconst kUsed = 1;\nconst kUnused = 1;\n\nint _private(int x) => x + 1;\n\nint viaPrivate(int x) => _private(x);\n")
M = "l1/p1_0"; wr(M + "/lib/x.dart", rd(M + "/lib/x.dart") + "\nconst kFolded = p0_0.kUsed + 1;\n")
for n in ("ex0", "ex1"):
    d = ["//extra/ex1"] if n == "ex0" else []
    wr(f"extra/{n}/lib/x.dart", ("import 'package:ex1/x.dart' as ex1;\n\n" if d else "") + f"int {n}(int x) => {'ex1.ex1(x)' if d else 'x'} + 2;\n")
    wr(f"extra/{n}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "{n}", srcs = glob(["lib/**/*.dart"]), package_name = "{n}", language_version = "3.11", visibility = ["//visibility:public"], deps = {json.dumps(d)})\n')
B = L + "/BUILD.bazel"; DEP = ("deps = []", 'deps = ["//extra/ex0"]'); MB = M + "/BUILD.bazel"
IMP = lambda p: (f"import 'package:ex0/x.dart' as ex0;\n" + rd(p) + "\nint viaNew(int x) => ex0.ex0(x);\n")
test = sorted(subprocess.run("ls l*/*/test/*.dart", shell=True, capture_output=True, text=True).stdout.split())[0]
E = [
 ("doc comment above a public function", lambda: sub(X0, "int f(int x) {", "/// Says more.\nint f(int x) {")),
 ("comment at the end of the file", lambda: {X0: rd(X0) + "// more\n"}),
 ("body of a private function", lambda: sub(X0, "=> x + 1;", "=> x + 2;")),
 ("body of a public function", lambda: sub(X0, "  return _memo[x] = acc;", "  acc += 1;\n  return _memo[x] = acc;")),
 ("new public function", lambda: {X0: rd(X0) + "\nint added(int x) => x;\n"}),
 ("new private function", lambda: {X0: rd(X0) + "\nint _added(int x) => x;\n\nint Function(int) get viaAdded => _added;\n"}),
 ("value of a const nobody reads", lambda: sub(X0, "kUnused = 1", "kUnused = 2")),
 ("value of a const one library folds", lambda: sub(X0, "kUsed = 1", "kUsed = 2")),
 ("new file nobody imports", lambda: {L + "/lib/src/new.dart": "int fresh(int x) => x;\n"}),
 ("new file and its import", lambda: {L + "/lib/src/new.dart": "int fresh(int x) => x;\n", X0: "import 'src/new.dart';\n" + rd(X0) + "\nint viaNew(int x) => fresh(x);\n"}),
 ("file nobody imports removed", lambda: {L + "/lib/src/spare.dart": None}),
 ("new import inside the package", lambda: {L + "/lib/src/f1.dart": "import 'f2.dart';\n\nint g1(int x) => g2(x) + 1;\n"}),
 ("new import of a declared package", lambda: {M + "/lib/src/f1.dart": "import 'package:p0_0/x.dart' as d;\n\nint g1(int x) => d.f(x) + 1;\n"}),
 ("new dependency in BUILD, not imported", lambda: sub(B, *DEP)),
 ("new dependency in BUILD, imported and used", lambda: {**sub(B, *DEP), X0: IMP(X0)}),
 ("the same one layer up", lambda: {**sub(MB, "deps = [", 'deps = ["//extra/ex0", '), M + "/lib/x.dart": IMP(M + "/lib/x.dart")}),
 ("a comment in BUILD", lambda: {B: rd(B) + "# more\n"}),
 ("a tag on the library", lambda: sub(B, 'visibility = ', 'tags = ["x"], visibility = ')),
 ("test body", lambda: sub(test, "isNonZero", "isNot(0)")),
 ("pubspec.lock: a comment", lambda: {"pubspec.lock": rd("pubspec.lock") + "# more\n"}),
 ("pubspec.lock: path 1.9.1 to 1.9.0", lambda: {"pubspec.lock": rd("pubspec.lock").replace("75cca69d1490965be98c73ceaea117e8a04dd21217b37b292c9ddbec0d955bc5", "087ce49c3f0dc39180befefc60fdb4acd8f8620e5682fe2476afd0b3688bb4af").replace('version: "1.9.1"', 'version: "1.9.0"')}),
]
F = [("--extra_dart_defines: a key nobody reads", ["--@rules_dart//dart:extra_dart_defines=UNREAD=1"], False), ("-c opt", ["-c", "opt"], True), ("-c dbg", ["-c", "dbg"], True)]
wr(L + "/lib/src/spare.dart", "int spare(int x) => x;\n")
def show(c): return ", ".join(f"{m} {n}" for m, n in c.most_common()) or "none"
def row(name, r):
    w, ran, had, idle, an, pr = r; n, h = sum(ran.values()), sum(had.values()); rows.append(dict(edit=name, wall=w, ran=ran, had=had, idle={k: v[:400] for k, v in idle.items()}, analyzed=an, processes=pr))
    line = f"| {name} | {w:.1f} s | {n} | {h} | {show(ran)} | {show(ran - had)} | {an} |"; print(line, "\n   ", pr, flush=True); return line
t = [f"### {arm}{', with the lint aspect' if lint else ''}", "", "| edit | wall | spawns run | had to | run | ran for nothing | analysis |", "|---|---|---|---|---|---|---|"]
print("first build:", row("first build", build(["--disk_cache=" + os.environ["RUNNER_TEMP"] + "/dc"]))); rows.clear()
for name, f in E:
    if only and not any(o in name for o in only): continue
    ch = f(); old = {p: (rd(p) if os.path.exists(p) else None) for p in ch}
    def put(m):
        for p, c in m.items():
            if c is None: os.remove(p)
            else: wr(p, c)
    put(ch)
    try: t.append(row(name, build()))
    except SystemExit as e: print(f"{name}: {e}"); t.append(f"| {name} | does not build | | | | | |")
    put(old); build()
for name, flags, loose in F:
    if only and not any(o in name for o in only): continue
    try: t.append(row(name, build(flags, loose)))
    except SystemExit as e: print(f"{name}: {e}"); t.append(f"| {name} | does not build | | | | | |")
    t.append(row(name + ", back", build((), loose))); t.append(row(name + ", again", build(flags, loose))); build((), loose)
open(os.environ["GITHUB_STEP_SUMMARY"], "a").write("\n".join(t) + "\n\n"); print("\n".join(t))
json.dump(rows, open(f"{out}/edits-{arm}{'-lint' if lint else ''}.json", "w"), indent=1)
