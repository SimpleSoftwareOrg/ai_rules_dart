#!/usr/bin/env python3
"""Counts the widget tests of DevTools, single and in groups of several sizes, in user-space instructions."""
import collections, json, os, re, shutil, subprocess, sys
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import insn

ALL = insn.Counter()
RULES, LAB = os.environ["RULES"], os.environ["LAB"]
KINDS = [int(k) for k in os.environ.get("KINDS", "5,10,20,40").split(",")]
REPS = int(os.environ.get("REPS", "2"))
WS, PKG = LAB + "/devtools", "packages/devtools_app"
FLUTTER = LAB + "/flutter"
G = 1e9


def sh(cmd, cwd=None, check=True): return subprocess.run(cmd, cwd=cwd, check=check)
def read(p): return open(p, encoding="utf-8").read()
def write(p, t): os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "w", encoding="utf-8").write(t)
def say(*a): print("REAL", *a, flush=True)


def prepare():
    spec = read(RULES + "/real_apps/devtools/app.yaml")
    commit, version = re.search(r"^commit: (\w+)", spec, re.M)[1], re.search(r"^flutter: ([\w.]+)", spec, re.M)[1]
    sh(["git", "init", "-q", WS]); sh(["git", "fetch", "-q", "--depth", "1", "https://github.com/flutter/devtools.git", commit], WS); sh(["git", "checkout", "-q", "FETCH_HEAD"], WS)
    sh(["git", "clone", "-q", "--depth", "1", "--branch", version, "https://github.com/flutter/flutter.git", FLUTTER])
    f, d = FLUTTER + "/bin/flutter", FLUTTER + "/bin/dart"
    sh([f, "--suppress-analytics", "pub", "get"], WS + "/packages/devtools_app")
    for p in ("packages/devtools_test", PKG): sh([d, "run", "build_runner", "build", "--delete-conflicting-outputs"], f"{WS}/{p}", check=False)
    sh(["git", "checkout", "-q", "pubspec.lock"], WS)
    for d in (".dart_tool", "packages/devtools_test/.dart_tool", PKG + "/.dart_tool", PKG + "/build"): shutil.rmtree(f"{WS}/{d}", ignore_errors=True)
    shutil.copytree(RULES + "/real_apps/devtools/overlay", WS, dirs_exist_ok=True)
    with open(WS + "/MODULE.bazel", "a") as m:
        for x in ("dart", "flutter"): m.write(f'\nlocal_path_override(module_name = "ai_rules_{x}", path = "{RULES}/rules_{x}")\n')
    b = f"{WS}/{PKG}/BUILD.bazel"; t = read(b); t = t[:t.index("# Self-contained widget tests of devtools_app")]
    write(b + ".top", t.replace("flutter_library(\n    name = \"devtools_app\",", "flutter_library(\n    name = \"devtools_app\",\n    visibility = [\"//visibility:public\"],").replace('"flutter_library", "flutter_test")', '"flutter_library", "flutter_test", "flutter_test_group")'))
    deps = re.findall(r"@deps//:\w+", t)
    write(f"{WS}/packages/devtools_test/BUILD.bazel", 'load("@rules_flutter//flutter:defs.bzl", "flutter_library")\n\nflutter_library(\n    name = "devtools_test",\n    testonly = True,\n    package_name = "devtools_test",\n    srcs = glob(["lib/**/*.dart"]),\n    visibility = ["//visibility:public"],\n    deps = [\n'
          + "".join(f'        "{x}",\n' for x in ["//packages/devtools_app", "//packages/devtools_app_shared", "//packages/devtools_shared"] + sorted(set(deps) | {"@deps//:flutter_test", "@deps//:integration_test", "@deps//:mockito"})) + "    ],\n)\n")
    return sorted(set(deps))


def sources(main):
    """The files below test/ that a test reaches, or None when one is missing."""
    root = f"{WS}/{PKG}"; seen, todo = {main}, [main]
    while todo:
        f = todo.pop()
        for u in re.findall(r"^\s*(?:import|export|part)\s+'([^']+)'", read(f"{root}/{f}"), re.M):
            if ":" in u: continue
            q = os.path.normpath(os.path.join(os.path.dirname(f), u))
            if not os.path.exists(f"{root}/{q}"): return None
            if q not in seen: seen.add(q); todo.append(q)
    return sorted(seen - {main})


def name(main): return main.removeprefix("test/").removesuffix(".dart").replace("/", "_")
def quoted(xs): return "[" + ", ".join(json.dumps(x) for x in xs) + "]"


def build_file(deps, tests, groups):
    out = [read(f"{WS}/{PKG}/BUILD.bazel.top"), "_DEPS = " + quoted([":devtools_app", "//packages/devtools_app_shared", "//packages/devtools_extensions", "//packages/devtools_shared", "//packages/devtools_test"]
           + sorted(set(deps) | {"@deps//:" + x for x in ("fake_async", "flutter_test", "mockito", "stager", "stream_channel", "test", "web_socket_channel")})) + "\n"]
    for t, srcs in tests.items(): out.append(f'flutter_test(name = "{name(t)}", size = "medium", main = "{t}", srcs = {quoted(srcs)}, deps = _DEPS)\n')
    for n, members in groups.items(): out.append(f'flutter_test_group(name = "{n}", size = "medium", tests = {quoted([name(m) for m in members])})\n')
    write(f"{WS}/{PKG}/BUILD.bazel", "\n".join(out))


def bazel(*a, quiet=True):
    r = subprocess.run(["bazel", *a], cwd=WS, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode not in (0, 3) or not quiet: print(r.stdout[-6000:], flush=True)
    return r


TEST = ["test", "--keep_going", "--jobs=4", "--local_test_jobs=4", "--test_timeout=600", "--noshow_progress", "--test_summary=none", "--test_output=summary"]


def labels(names): return [f"//{PKG}:{n}" for n in names]


def run(names, *flags):
    write(LAB + "/targets", "\n".join(labels(names)) + "\n")
    return bazel(*TEST, *flags, "--target_pattern_file=" + LAB + "/targets")


def outcome(n):
    """(files with a red test, whether all is green, first lines that say why)"""
    d = f"{WS}/bazel-testlogs/{PKG}/{n}"; bad, why = set(), []
    try: root = ET.parse(d + "/test.xml").getroot()
    except Exception as e: return bad, False, [f"no test.xml: {type(e).__name__}"]
    for s in root.iter("testsuite"):
        red = [c for c in s.iter("testcase") if c.find("failure") is not None or c.find("error") is not None]
        if red: bad.add(s.get("name") or ""); why.append(f"{s.get('name')}: {len(red)} red, {red[0].get('name')}")
    return bad, not bad, why


def split(tests, size):
    """Groups of at most `size` in the order of the folders."""
    ts = sorted(tests, key=lambda t: (os.path.dirname(t), t)); return [ts[i:i + size] for i in range(0, len(ts), size)]


def count(what, names, *flags):
    before = ALL.read(); r = run(names, *flags); n = ALL.read() - before
    m = re.search(r"Executed (\d+) out of (\d+)", r.stdout); red = [x for x in names if not outcome(x)[1]]
    say(f"count|{what}|{n / G:.1f}|{m[0] if m else '-'}|exit {r.returncode}|red {len(red)} {red[:4]}"); return n


EDIT = {}
def edit(path, k, pattern, repl):
    p = f"{WS}/{path}"; EDIT.setdefault(p, read(p)); t, n = re.subn(pattern, lambda m: m[0] + repl.format(k=k), EDIT[p], count=1, flags=re.M)
    if n != 1: sys.exit(f"no place for the edit in {path}")
    write(p, t)


def undo():
    for p, t in EDIT.items(): write(p, t)
    EDIT.clear()


def main():
    deps = prepare(); root = f"{WS}/{PKG}"
    mains = sorted(os.path.relpath(os.path.join(d, f), root) for d, _, fs in os.walk(root + "/test") for f in fs if f.endswith("_test.dart"))
    tests = {t: s for t in mains if (s := sources(t)) is not None}; say(f"{len(mains)} test files, {len(tests)} with all their sources; without: {[t for t in mains if t not in tests]}")
    build_file(deps, tests, {}); r = run([name(t) for t in tests]); print(r.stdout[-5000:], flush=True)
    red = {t: outcome(name(t)) for t in tests}
    for t, (_, ok, why) in red.items():
        if not ok: say(f"alone red|{t}|{why[:2]}")
    tests = {t: s for t, s in tests.items() if red[t][1]}; say(f"{len(tests)} pass alone"); 
    if len(tests) < 20: sys.exit("too few tests")
    r = run([name(t) for t in tests], "--nocache_test_results"); flaky = [t for t in tests if not outcome(name(t))[1]]; say(f"red in a second run alone: {flaky}")
    tests = {t: s for t, s in tests.items() if t not in flaky}

    # What each file costs by itself: the instructions of its test process.
    wrap = LAB + "/wrap.sh"; write(wrap, f'#!/bin/bash\nexec python3 {os.path.abspath(insn.__file__)} "$@"\n'); os.chmod(wrap, 0o755)
    def own(names):
        run(names, "--nocache_test_results", f"--run_under={wrap}", "--spawn_strategy=local"); res = {}
        for n in names:
            m = re.findall(r"^(\d+) instructions$", read(f"{WS}/bazel-testlogs/{PKG}/{n}/test.log"), re.M)
            if m: res[n] = int(m[-1])
        return res
    alone = own([name(t) for t in tests]); v = sorted(alone.values())
    if not v: sys.exit("no counts of the test processes")
    say(f"process alone|sum {sum(v) / G:.1f}|least {v[0] / G:.2f}|10 % {v[len(v) // 10] / G:.2f}|median {v[len(v) // 2] / G:.2f}|90 % {v[len(v) * 9 // 10] / G:.2f}|most {v[-1] / G:.2f}"); say("process alone, all|" + json.dumps({k: round(x / G, 2) for k, x in alone.items()}))

    # Which files a group takes, for each size: take out what is red until all are green.
    plans, left = {}, {}
    for size in KINDS:
        keep = list(tests); out = {}
        for turn in range(8):
            groups = {f"g{size}_{i}": m for i, m in enumerate(split(keep, size)) if len(m) > 1}; build_file(deps, tests, groups); r = run(list(groups)); gone = {}
            if r.returncode == 1: print(r.stdout[-3000:], flush=True)
            for n, members in groups.items():
                bad, ok, why = outcome(n)
                if ok: continue
                log = f"{WS}/bazel-testlogs/{PKG}/{n}/test.log"; text = read(log) if os.path.exists(log) else ""; says = re.findall(r"flutter_test_group: .{0,220}", text, re.S)
                hit = [m for m in members if any(b.endswith(m) for b in bad)] or [m for m in members if any(m in x for x in says)][:1]
                if not hit: say(f"unclear|{n}|{why[:2]}|{text[-1500:]!r}"); hit = members
                for m in hit: gone[m] = ([" ".join(x.split())[:200] for x in says if m in x] or [w for w in why if m in w] or ["?"])[0]
            for m, w in gone.items(): out[m] = w; say(f"leaves|{size}|turn {turn}|{m}|{w}")
            if not gone: break
            keep = [m for m in keep if m not in gone]
        plans[size] = groups; left[size] = [m for m in tests if m not in keep] + [m for g in split(keep, size) if len(g) == 1 for m in g]; say(f"plan|{size}|{len(groups)} groups with {sum(map(len, groups.values()))} of {len(tests)} files|{len(out)} left out")
    every = {n: m for p in plans.values() for n, m in p.items()}; build_file(deps, tests, every)
    arms = {"single": [name(t) for t in tests]} | {f"g{s}": list(p) + [name(m) for m in left[s]] for s, p in plans.items()}

    # Another order of the files and of the tests inside them.
    for seed in (1, 2, 3):
        flag = f"--test_arg=--test-randomize-ordering-seed={seed}"; run(arms["single"], flag); s = [n for n in arms["single"] if not outcome(n)[1]]; say(f"order|{seed}|alone red {s}")
        for size, p in plans.items():
            run(list(p), flag); say(f"order|{seed}|{size}|" + json.dumps([[n, sorted(outcome(n)[0]), outcome(n)[2][:2]] for n in p if not outcome(n)[1]]))
    for arm, p in plans.items():
        o = own(list(p)); say(f"process in groups|{arm}|sum {sum(o.values()) / G:.1f}|the same files alone {sum(alone[name(m)] for ms in p.values() for m in ms) / G:.1f}")

    heavy = sorted((m for m in tests if all(m not in left[s] for s in plans)), key=lambda m: alone.get(name(m), 0)); picks = {"median": heavy[len(heavy) // 2], "heaviest": heavy[-1]}; say(f"tests to edit: {picks}")
    low = PKG + "/lib/src/shared/primitives/utils.dart"; body = r"^(?:String|bool|int|double|num) \w+\(.*\) \{$"
    shared = "//packages/devtools_app_shared/..."
    for rep in range(1, REPS + 1):
        for arm, names in arms.items():
            undo(); bazel("clean"); bazel("test", "--jobs=4", "--test_summary=none", "--noshow_progress", shared); w = f"{arm} {rep}"
            count(f"{w}|clean", names)
            for k in (1, 2): edit(low, f"{rep}{k}", body, "\n  assert({k} == {k});"); count(f"{w}|low body edit {k}", names)
            for what, m in picks.items():
                for k in (1, 2): edit(f"{PKG}/{m}", f"{rep}{k}", r"^(?:Future<void>|void)?\s*main\(\)(?: async)? \{$", "\n  assert({k} == {k});"); count(f"{w}|edit {k} of the {what} test", names)
    say("DONE")


main()
