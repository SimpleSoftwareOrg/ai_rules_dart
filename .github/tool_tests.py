#!/usr/bin/env python3
"""Runs the tests of the tools that a pull request changes, on the system of this machine (tool-tests.yaml).

  tool_tests.py --changed BASE       the modules with a changed tool since the commit BASE, for $GITHUB_OUTPUT
  tool_tests.py --which MODULE BASE  the tests below the tool folders that reach a changed file, for $GITHUB_OUTPUT
  tool_tests.py --test               run them ($TESTS, what --which found) on the system of this machine

Which tests reach a file is Bazel's answer, through declared sources, data and deps, without the toolchain (every test
depends on every tool through it). One Linux machine asks: the query loads the tools of all systems, and filled the disk
of a Windows machine. A changed BUILD or .bzl file, or a deleted file, stands for its whole package. A query that fails
is an error. A changed file that no test reaches is only named.

A change of this job itself runs every tool test of rules_flutter, and of rules_dart those of its small tools: the
others take an hour.

A test of tool_tests_known_failures.tsv runs all the same. Its failure is no error, but its success is: whoever repairs a
test takes it off the list, so that the list only gets shorter.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
KNOWN = os.path.join(HERE, "tool_tests_known_failures.tsv")
# Per module its Bazel workspaces with tools, the inner ones first, and the packages below which files and tests count. A
# change of this job runs all tests of the first. Not `//...`: the tests of the rules reach most tools too, and the merge
# queue runs them.
WORKSPACES = {
    "rules_dart": {"rules_dart/tools": ["//..."], "rules_dart": ["//dart/private/tools/..."]},
    "rules_flutter": {"rules_flutter": ["//flutter/private/android_model/...", "//flutter/private/tools/...", "//tools/..."]},
}
SELF = (".github/tool_tests.py", ".github/tool_tests_known_failures.tsv", ".github/workflows/tool-tests.yaml")
SYSTEMS = {"linux": "linux", "darwin": "macos", "win32": "windows"}


def of_module(module, paths):
    """{workspace: its changed tool files, relative to it}; None for a workspace of which every test runs."""
    out = {}
    for path in paths:
        for workspace, patterns in WORKSPACES[module].items():
            if not path.startswith(workspace + "/"):
                continue
            file = path[len(workspace) + 1:]
            if not file.endswith(".md") and any(("//" + file).startswith(p[:-3].rstrip("/") + "/") for p in patterns):
                out.setdefault(workspace, []).append(file)
            break
    if any(p in SELF for p in paths):
        out[next(iter(WORKSPACES[module]))] = None
    return out


def package(file, exists):
    folder = os.path.dirname(file)
    while folder and not exists(folder + "/BUILD.bazel"):
        folder = os.path.dirname(folder)
    return folder


def label(file, exists):
    """What stands for a changed file in the query, and whether that is the file itself."""
    folder = package(file, exists)
    if not exists(file) or os.path.basename(file) == "BUILD.bazel" or file.endswith(".bzl"):
        return f"//{folder}:*", False
    return f"//{folder}:{file[len(folder):].lstrip('/')}", True


def known(text, system):
    """{workspace//label: cause} for the system; the list has a cause for every line."""
    out = {}
    for number, line in enumerate(text.splitlines(), 1):
        if not line or line.startswith("#"):
            continue
        cells = line.split("\t")
        if len(cells) != 3 or cells[0] not in SYSTEMS.values() or "//" not in cells[1] or len(cells[2].split()) < 3:
            raise ValueError(f"line {number}: not system, workspace//label and the cause in a few words, with tabs between")
        if cells[0] == system:
            if cells[1] in out:
                raise ValueError(f"line {number}: {cells[1]} stands there twice")
            out[cells[1]] = cells[2]
    return out


def results(events, tests):
    """{test: passed} from Bazel's events. A test without a result failed; one that does not fit the system is left out."""
    passed, skipped = {}, set()
    for event in events:
        of = event.get("id", {})
        if "testSummary" in event:
            test = of["testSummary"]["label"]
            passed[test] = passed.get(test, True) and event["testSummary"].get("overallStatus") in ("PASSED", "FLAKY")
        elif event.get("aborted", {}).get("reason") == "SKIPPED":
            skipped.update(v["label"] for v in of.values() if "label" in v)
    return {t: passed.get(t, False) for t in tests if t not in skipped or t in passed}


def judge(code, passed, causes):
    """The errors of one workspace: `code` is Bazel's exit code, `causes` the known failures by label."""
    errors = [f"{t} failed" for t, ok in sorted(passed.items()) if not ok and t not in causes]
    errors += [f"{t} passes now: take it off tool_tests_known_failures.tsv" for t, ok in sorted(passed.items()) if ok and t in causes]
    # 4: no test ran, which is right when none fits this system.
    if code != 0 and all(passed.values()) and (passed or code != 4):
        errors.append(f"Bazel ended with {code}, though every test passed: see its log")
    return errors


def summarize(lines):
    text = "\n".join([*lines, ""])
    print(text, file=sys.stderr)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as out:
            out.write(text)


def query(workspace, expression):
    done = subprocess.run(["bazel", "query", "--noshow_progress", "--noimplicit_deps", "--notool_deps", expression],
                          cwd=workspace, stdout=subprocess.PIPE, text=True)
    if done.returncode:
        summarize([f"### bazel query failed in {workspace}", f"`{expression}`"])
        sys.exit(f"::error::bazel query failed in {workspace}: see the log above")
    return set(done.stdout.split())


def tests_of(workspace, files):
    """(the tests to run, the changed files that none of them reaches)"""
    patterns = " + ".join(WORKSPACES[next(m for m in WORKSPACES if workspace in WORKSPACES[m])][workspace])
    tests = 'kind(".*_test rule", {}) except attr(tags, "[\\[ ]manual[,\\]]", ' + patterns + ")"
    if files is None:
        return query(workspace, tests.format(patterns)), []

    def exists(file):
        return os.path.isfile(os.path.join(workspace, file))

    found, alone, in_targets = set(), [], {}
    for file in files:
        name, itself = label(file, exists)
        folder = name[:name.index(":")]
        if folder not in in_targets:
            in_targets[folder] = query(workspace, f'kind("source file", deps({folder}:all, 1))') if itself else set()
        reached = query(workspace, tests.format(f'rdeps({patterns}, "{name}")')) if not itself or name in in_targets[folder] else set()
        found |= reached
        if not reached:
            alone.append(file)
    return found, alone


def bazel_test(workspace, tests):
    with tempfile.TemporaryDirectory() as scratch:
        names, events = os.path.join(scratch, "tests"), os.path.join(scratch, "events")
        with open(names, "w", encoding="utf-8") as out:
            out.write("\n".join(sorted(tests)))
        # Lint is the same on every system: Linux does it.
        lint = [] if sys.platform == "linux" else ["--output_groups=-dart_analyze"]
        code = subprocess.run(["bazel", "test", "--keep_going", "--test_output=errors", "--skip_incompatible_explicit_targets",
                               f"--target_pattern_file={names}", f"--build_event_json_file={events}", *lint], cwd=workspace).returncode
        with open(events, encoding="utf-8") as lines:
            return code, results((json.loads(line) for line in lines), tests)


def changed(base):
    diff = subprocess.run(["git", "diff", "--no-renames", "--name-only", base, "HEAD"], stdout=subprocess.PIPE, text=True, check=True)
    return diff.stdout.splitlines()


def which(module, base):
    """{workspace: its tests}, without a workspace that has none"""
    found, summary = {}, [f"### Tool tests of {module}"]
    for workspace, files in of_module(module, changed(base)).items():
        tests, alone = tests_of(workspace, files)
        if tests:
            found[workspace] = sorted(tests)
        summary.append(f"- `{workspace}`: {len(tests)} tests reach a changed tool.")
        summary += [f"- No tool test reaches `{workspace}/{file}`." for file in alone]
    summarize(summary)
    return found


def test(found):
    system = SYSTEMS[sys.platform]
    summary, failed = [f"### Tool tests on {system}"], False
    with open(KNOWN, encoding="utf-8") as text:
        listed = known(text.read(), system)
    for workspace, tests in found.items():
        code, passed = bazel_test(workspace, tests)
        causes = {k[len(workspace):]: v for k, v in listed.items() if k.startswith(workspace + "//")}
        errors = judge(code, passed, causes)
        failed = failed or bool(errors)
        for line in errors:
            print(f"::error::{workspace}{line}")
            summary.append(f"- **error:** {workspace}{line}")
        bad = [t for t, ok in sorted(passed.items()) if not ok and t in causes]
        summary.append(f"- `{workspace}`: {sum(passed.values())} of {len(passed)} tests passed, {len(bad)} known failures.")
        summary += [f"  - `{t}`: {causes[t]}" for t in bad]
    summarize(summary)
    return 1 if failed else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--changed", metavar="BASE")
    parser.add_argument("--which", nargs=2, metavar=("MODULE", "BASE"))
    parser.add_argument("--test", action="store_true")
    args = parser.parse_args()
    if args.test:
        return test(json.loads(os.environ["TESTS"]))
    if args.which:
        found = which(*args.which)
        print("tests=" + (json.dumps(found) if found else ""))
        return 0
    paths = changed(args.changed)
    for module in WORKSPACES:
        print(f"{module}={'true' if of_module(module, paths) else 'false'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
