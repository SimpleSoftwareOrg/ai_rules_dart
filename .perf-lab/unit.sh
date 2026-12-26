#!/bin/bash
# unit.sh: the unit tests of the change on the rules at 845e394e3; then the new tests with each part of the change taken out.
# Every new test has to fail at least once.
cd "$RULES" && git apply "$GITHUB_WORKSPACE/.perf-lab/change.patch" && cd rules_dart || exit 2
cat > /tmp/mutants.py <<'P'
import glob, re, shutil, subprocess, sys
F = "dart/private/tools/module_compiler.dart"; T = "dart/private/tools/module_compiler_test.dart"; G = "modules that are being edited"
change, test = open(F).read(), open(T).read()
def run(name):
    r = subprocess.run(["bazel", "test", "--keep_going", "//dart/private/tools:module_compiler_test"], capture_output=True, text=True)
    logs = "".join(open(f, errors="replace").read() for f in glob.glob("bazel-testlogs/dart/private/tools/module_compiler_test/shard_*/test.log"))
    failed = {m.strip() for m in re.findall(r"^\d\d:\d\d \+\d+(?: ~\d+)? -\d+: (.*) \[E\]$", logs, re.M)}; ok = "Some tests failed" in logs or "All tests passed" in logs
    print(f"== {name}: exit {r.returncode}, failed: {sorted(f.split(G)[-1].strip() for f in failed)}", flush=True)
    if not ok: print((r.stdout + r.stderr)[-3000:], logs[-2000:])
    assert ok, "no test ran"
    return r.returncode, failed
code, failed = run("the whole change, all tests of the file")
if code: raise SystemExit("the change fails its tests")
i = test.index(f"group('{G}'"); j = test.index("      });\n\n      test('is on in a compile by itself", i); names = [G + " " + n for n in re.findall(r"^ {16}'([^']*)',$|^ {14}\('([^']*)', '", test[i:j], re.M) for n in n if n and " " in n and not n.startswith("-")] + [G + " " + n for n in re.findall(r"^ {8}test\('([^']*)'", test[i:j], re.M)]
print("new tests:", len(names)); [print("  ", n) for n in names]
open(T, "w").write(test[:j] + "      }, solo: true);" + test[j + 9:])   # only the new ones, for speed
killed = set()
def mutant(name, *pairs):
    s = change
    for a, b, n in pairs: assert s.count(a) == n, (name, s.count(a)); s = s.replace(a, b)
    open(F, "w").write(s); _, failed = run("taken out: " + name); hit = {n for n in names if any(f.endswith(n) for f in failed)}; killed.update(hit)
    if not hit: print("   NO TEST SAW IT"); missed.append(name)
missed = []
R = "min(keptRssCapMb, (maxRssMb ?? 0) + (_modules.totalBytes >> 20))"
mutant("the room for edited packages", ("holdsEdited && _hasRoomForEdited(rss)", "holdsEdited && rss < 0", 1))
mutant("the cap", (R, "(maxRssMb ?? 0) + (_modules.totalBytes >> 20)", 1))
mutant("hard limit and cost as a bound", (R, "keptRssCapMb", 1))
mutant("a later limit ends the room", ("      keptRssCapMb = 0;\n", "", 2))
mutant("the second reading", ("          over = overLimit();\n", "", 1))
mutant("the collection", ("          collectBeforeDrop &&\n", "          rss < 0 &&\n", 1))
mutant("dropping when a collection is not enough", ("          over = overLimit();\n", "          over = null;\n", 1))
mutant("only with edited packages", ("_modules.length > _modules.uneditedKeys.length", "_modules.length >= 0", 1))
left = [n for n in names if n not in killed]; print("tests that never failed:", left); print("parts no test saw:", missed); sys.exit(bool(left or missed))
P
python3 -u /tmp/mutants.py
