#!/usr/bin/env python3
"""Runs the tests of the tools that a pull request changes, on the system of this machine (tool-tests.yaml).

  tool_tests.py --changed BASE        the modules with a changed tool since the commit BASE, for $GITHUB_OUTPUT
  tool_tests.py --which MODULE [BASE] the tests below the tool folders that reach a changed file, or all; to $GITHUB_OUTPUT
  tool_tests.py --test                run them ($TESTS, what --which found) on the system of this machine

Which tests reach a file is Bazel's answer, through declared sources, data and deps, without the toolchain (every test
depends on every tool through it). It does not matter which package names the file. One Linux machine asks: the query
loads the tools of all systems, and filled the disk of a Windows machine. A changed BUILD file, or a deleted file, stands
for its whole package, and a .bzl file for every package that loads it. A query that fails is an error. A changed file that
no test reaches is only named.

A change of this job itself, and the nightly run (tool-tests-nightly.yaml), take every tool test of rules_flutter, and of
rules_dart those of its small tools: the others take half an hour on each system. They also compare the answers for all
tool files with a second query, so that no file is called unreached by mistake.

A test of tool_tests_known_failures.tsv runs all the same. Its failure is no error, but its success is, and so is another
number of failed cases: whoever repairs a test takes it off the list, and nobody breaks more of it unseen.
"""
import argparse
import collections
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request
import xml.etree.ElementTree

HERE = os.path.dirname(os.path.abspath(__file__))
KNOWN = os.path.join(HERE, "tool_tests_known_failures.tsv")
# Runs a Bazel command again when a download failed on the network and no test ran.
RETRY = os.path.dirname(HERE).replace(os.sep, "/") + "/rules_flutter/.github/scripts/e2e_with_fetch_retry.sh"
# Per module its Bazel workspaces with tools, the inner ones first, and the packages below which files and tests count. A
# change of this job runs all tests of the first. Not `//...`: the tests of the rules reach most tools too, and the merge
# queue runs them.
WORKSPACES = {
    "rules_dart": {"rules_dart/tools": ["//..."], "rules_dart": ["//dart/private/tools/..."]},
    "rules_flutter": {"rules_flutter": ["//flutter/private/android_model/...", "//flutter/private/tools/...", "//tools/..."]},
}
SELF = (".github/tool_tests.py", ".github/tool_tests_known_failures.tsv", ".github/workflows/tool-tests.yaml")
SYSTEMS = {"linux": "linux", "darwin": "macos", "win32": "windows"}
SPELLED = {"linux": "Linux", "macos": "macOS", "windows": "Windows"}
Result = collections.namedtuple("Result", "passed failed cases")  # did it pass, its failed cases, all its cases (0: it did not run)
Known = collections.namedtuple("Known", "failed cases cause")


def patterns_of(workspace):
    return next(w[workspace] for w in WORKSPACES.values() if workspace in w)


def below(patterns, file):
    return any(("//" + file).startswith(p[:-3].rstrip("/") + "/") for p in patterns)


def of_module(module, paths):
    """{workspace: its changed tool files, relative to it}; None for a workspace of which every test runs."""
    out = {}
    for path in paths:
        for workspace, patterns in WORKSPACES[module].items():
            if not path.startswith(workspace + "/"):
                continue
            file = path[len(workspace) + 1:]
            if not file.endswith(".md") and below(patterns, file):
                out.setdefault(workspace, []).append(file)
            break
    if any(p in SELF for p in paths):
        out[next(iter(WORKSPACES[module]))] = None
    return out


def path_of(label):
    """The file of a label of the main repository, else None."""
    if not label.startswith("//"):
        return None
    folder, _, name = label[2:].partition(":")
    return f"{folder}/{name}" if folder else name


class Graph:
    """What the tool tests of a workspace depend on: the targets of `bazel query --output=streamed_jsonproto`."""

    def __init__(self, lines, patterns):
        self.users = collections.defaultdict(set)  # the targets that name a target
        self.files, self.packages, self.loads, self.tests = {}, collections.defaultdict(set), collections.defaultdict(set), set()
        for line in lines:
            target = json.loads(line)
            if target["type"] == "RULE":
                rule = target["rule"]
                name = rule["name"]
                for used in rule.get("ruleInput", []):
                    self.users[used].add(name)
                tags = [t for a in rule.get("attribute", []) if a["name"] == "tags" for t in a.get("stringListValue", [])]
                file = path_of(name)
                if rule["ruleClass"].endswith("_test") and "manual" not in tags and file and below(patterns, file):
                    self.tests.add(name)
            elif target["type"] == "GENERATED_FILE":
                name = target["generatedFile"]["name"]
                self.users[target["generatedFile"]["generatingRule"]].add(name)
            elif target["type"] == "SOURCE_FILE":
                name = target["sourceFile"]["name"]
                if path_of(name):
                    self.files[path_of(name)] = name
                    for loaded in target["sourceFile"].get("subinclude", []):
                        self.loads[path_of(loaded)].add(name.partition(":")[0])
            else:
                continue
            if name.startswith("//"):
                self.packages[name.partition(":")[0]].add(name)

    def tests_of(self, targets):
        seen, left = set(targets), list(targets)
        while left:
            new = self.users.get(left.pop(), set()) - seen
            seen |= new
            left += new
        return seen & self.tests

    def reach(self, file, exists, ignored):
        """The tests that reach a changed file. `ignored` holds the folders of .bazelignore, where Bazel sees no package."""
        parents = [file]
        while os.path.dirname(parents[-1]):
            parents.append(os.path.dirname(parents[-1]))
        # The file itself, or a folder that a target names as a whole.
        targets = {self.files[p] for p in parents if p in self.files}
        if any(p in ignored for p in parents):
            return self.tests_of(targets)
        folders = set(self.loads.get(file, ()))
        if not exists(file) or os.path.basename(file) == "BUILD.bazel" or file.endswith(".bzl"):
            folders.add("//" + next((p for p in parents[1:] if exists(p + "/BUILD.bazel")), ""))
        for folder in folders:
            targets |= self.packages.get(folder, set())
        return self.tests_of(targets)


def known(text, system):
    """{workspace//label: Known} for the system; the list has a cause for every line."""
    out = {}
    for number, line in enumerate(text.splitlines(), 1):
        if not line or line.startswith("#"):
            continue
        cells = line.split("\t")
        cases = re.fullmatch(r"([1-9]\d*)/([1-9]\d*)", cells[2]) if len(cells) == 4 else None
        if not cases or cells[0] not in SYSTEMS.values() or "//" not in cells[1] or len(cells[3].split()) < 3:
            raise ValueError(f"line {number}: not system, workspace//label, failed/all cases and the cause in a few words, with tabs between")
        if cells[0] == system:
            if cells[1] in out:
                raise ValueError(f"line {number}: {cells[1]} stands there twice")
            out[cells[1]] = Known(int(cases[1]), int(cases[2]), cells[3])
    return out


def read(uri):
    """A file that Bazel names by its address, or nothing."""
    try:
        with open(urllib.request.url2pathname(urllib.parse.urlsplit(uri).path), encoding="utf-8", errors="replace") as text:
            return text.read()
    except OSError:
        return ""


def count(xml_text, log):
    """(failed cases, all cases) of a test run; (1, 1) when it says nothing about its cases."""
    try:
        cases = list(xml.etree.ElementTree.fromstring(xml_text).iter("testcase"))
    except xml.etree.ElementTree.ParseError:
        cases = []
    # The Java tests have no cases in the file that Bazel writes for them: they print one such line for each.
    lines = len(re.findall(r"^FAIL: ", log, re.MULTILINE))
    if len(cases) < 2:
        return max(lines, 1), max(lines, 1)
    return sum(any(part.tag in ("failure", "error") for part in case) for case in cases), len(cases)


def results(events, tests, read_file=read):
    """({test: Result}, the tests that do not fit this system) from Bazel's events. A test without a result failed."""
    passed, skipped, outputs = {}, set(), collections.defaultdict(dict)
    for event in events:
        of = event.get("id", {})
        if "testSummary" in event:
            test = of["testSummary"]["label"]
            passed[test] = passed.get(test, True) and event["testSummary"].get("overallStatus") in ("PASSED", "FLAKY")
        elif "testResult" in event:
            files = {f["name"]: f.get("uri", "") for f in event["testResult"].get("testActionOutput", [])}
            part = of["testResult"]
            outputs[part["label"]][part.get("run"), part.get("shard")] = files  # the last attempt counts
        elif event.get("aborted", {}).get("reason") == "SKIPPED":
            skipped.update(v["label"] for v in of.values() if "label" in v)
    out = {}
    for test in tests:
        if passed.get(test, False):
            out[test] = Result(True, 0, 0)
        elif test in passed or test not in skipped:
            counts = [count(read_file(f.get("test.xml", "")), read_file(f.get("test.log", ""))) for f in outputs[test].values()]
            out[test] = Result(False, sum(c[0] for c in counts), sum(c[1] for c in counts))
    return out, sorted(set(tests) - set(out))


def judge(code, outcome, listed):
    """{test: what is wrong}, and "" for Bazel itself: `code` is its exit code, `listed` the known failures by label."""
    errors = {}
    for test, result in sorted(outcome.items()):
        old = listed.get(test)
        if result.passed and old:
            errors[test] = "passes now: take it off .github/tool_tests_known_failures.tsv"
        elif not result.passed and not result.cases:
            errors[test] = "was not built or did not run: see the errors in the log"
        elif not result.passed and not old:
            errors[test] = f"failed ({result.failed} of {result.cases} cases)" if result.cases > 1 else "failed"
        elif not result.passed and result.cases == 1 < old.cases:
            errors[test] = (f"did not load or ran out of time, so its {old.cases} cases have no result: see its output in the log, "
                            "and leave .github/tool_tests_known_failures.tsv as it is")
        elif not result.passed and (result.failed != old.failed or result.cases < old.cases):
            errors[test] = (f"is a known failure, but not like this: {result.failed} of {result.cases} cases failed, and the list says "
                            f"{old.failed} of {old.cases}. If that is right, write {result.failed}/{result.cases} in "
                            ".github/tool_tests_known_failures.tsv")
    # 4: no test ran, which is right when none fits this system.
    if code != 0 and all(r.passed for r in outcome.values()) and (outcome or code != 4):
        errors[""] = f": Bazel ended with {code}, though every test passed: see its log"
    return errors


def advice(system, workspace, errors, why):
    """What the author of a stopped pull request needs to know."""
    failed = sorted(t for t in errors if t)
    lines = [f"#### {workspace} on {SPELLED[system]}: what to do", ""]
    for test in failed:
        lines.append(f"- `{test}` {errors[test]}. It ran because {why.get(test, 'of this change')}.")
    if "" in errors:
        lines.append(f"- {errors[''][2:]}.")
    if failed:
        elsewhere = "The merge queue runs them too." if system == "linux" else f"They run on {SPELLED[system]} only at night and when a change reaches them."
        lines += [
            "",
            f"{elsewhere} The log of this job has the output of a failed test below `Test output for`. To repeat it on such a machine:",
            "", "```", f"cd {workspace}", f"bazel test --test_output=errors {' '.join(failed)}", "```", "",
            "Without such a machine, push again: this job runs again. When your change is not the cause, look at the last runs of "
            "`Tool tests nightly` on main and at the open issues (#1793 has the known failures), and say so in the pull request.",
        ]
    return lines + [""]


def summarize(lines):
    text = "\n".join([*lines, ""])
    print(text, file=sys.stderr)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as out:
            out.write(text)


def retried(command, workspace):
    # By its full path: Windows has another `bash` in its system folder, which it would take first.
    return subprocess.run([shutil.which("bash"), RETRY, *command], cwd=workspace, stdout=sys.stderr).returncode


def query(workspace, expression, *flags):
    with tempfile.TemporaryDirectory() as scratch:
        answer = os.path.join(scratch, "answer")
        if retried(["bazel", "query", "--noshow_progress", "--noimplicit_deps", "--notool_deps", f"--output_file={answer}", *flags,
                    expression], workspace):
            summarize([f"### bazel query failed in {workspace}", f"`{expression}`"])
            sys.exit(f"::error::bazel query failed in {workspace}: see the log above")
        with open(answer, encoding="utf-8") as text:
            return text.read().splitlines()


def graph_of(workspace):
    patterns = patterns_of(workspace)
    everything = " + ".join(p + ":*" for p in patterns)
    return Graph(query(workspace, f"deps({everything})", "--output=streamed_jsonproto", "--proto:output_rule_attrs=tags"), patterns)


def ignored_in(workspace):
    try:
        with open(os.path.join(workspace, ".bazelignore"), encoding="utf-8") as text:
            return {line.strip().rstrip("/") for line in text if line.strip() and not line.startswith("#")}
    except FileNotFoundError:
        return set()


def tests_of(workspace, graph, files):
    """({test: the changed files that it reaches}, the files that no test reaches)"""
    ignored = ignored_in(workspace)
    found, alone = collections.defaultdict(list), []
    for file in files:
        tests = graph.reach(file, lambda f: os.path.isfile(os.path.join(workspace, f)), ignored)
        for test in tests:
            found[test].append(file)
        if not tests:
            alone.append(file)
    return found, alone


def git_paths(*command):
    # -z: git writes any other name than plain ASCII in quotation marks otherwise.
    done = subprocess.run(["git", *command, "-z"], stdout=subprocess.PIPE, check=True)
    return [os.fsdecode(name) for name in done.stdout.split(b"\0") if name]


def changed(base):
    return git_paths("diff", "--no-renames", "--name-only", base, "HEAD")


def called_unreached_by_mistake(workspace, graph):
    """The tool files that a test depends on by Bazel's own list, and for which `tests_of` finds no test."""
    patterns = patterns_of(workspace)
    files = [f[len(workspace) + 1:] for f in git_paths("ls-files", workspace) if below(patterns, f[len(workspace) + 1:])]
    read_by_tests = {path_of(label) for label in query(workspace, "deps(" + " + ".join(sorted(graph.tests)) + ")")}
    _, alone = tests_of(workspace, graph, files)
    return [f for f in alone if f in read_by_tests], len(files), len(alone)


def reason(files):
    more = f" and {len(files) - 1} more changed files that it depends on" if len(files) > 1 else ", which it depends on"
    return f"this pull request changes `{files[0]}`{more}"


def which(module, base):
    """{workspace: {test: why it runs}}, without a workspace that has none"""
    found, summary, mistakes = {}, [f"### Tool tests of {module}"], []
    whole = {next(iter(WORKSPACES[module])): None}
    asked = of_module(module, changed(base)) if base else whole
    checks = list(WORKSPACES[module]) if None in asked.values() else []
    for workspace in [*asked, *(w for w in checks if w not in asked)]:
        graph = graph_of(workspace)
        if workspace in asked:
            files, alone = asked[workspace], []
            if files is None:
                tests = {t: "this pull request changes the job itself" if base else "all tool tests run every night" for t in graph.tests}
                summary.append(f"- `{workspace}`: all {len(tests)} tool tests.")
            else:
                tests, alone = tests_of(workspace, graph, files)
                tests = {t: reason(f) for t, f in tests.items()}
                summary.append(f"- `{workspace}`: {len(tests)} tests reach a changed tool.")
            if tests:
                found[workspace] = dict(sorted(tests.items()))
            summary += [f"- No tool test reaches `{workspace}/{file}`." for file in alone]
        if workspace in checks:
            wrong, files, alone = called_unreached_by_mistake(workspace, graph)
            mistakes += [f"{workspace}/{file}" for file in wrong]
            summary.append(f"- `{workspace}`: {files} tool files looked at, {alone} of them reached by no tool test, {len(wrong)} by mistake.")
    summarize(summary)
    if mistakes:
        sys.exit("::error::tool_tests.py says that no test reaches these files, but Bazel names one: " + ", ".join(mistakes))
    return found


def bazel_test(workspace, tests):
    with tempfile.TemporaryDirectory() as scratch:
        names, events = os.path.join(scratch, "tests"), os.path.join(scratch, "events")
        with open(names, "w", encoding="utf-8") as out:
            out.write("\n".join(sorted(tests)))
        # Lint is the same on every system: Linux does it.
        lint = [] if sys.platform == "linux" else ["--output_groups=-dart_analyze"]
        flags = ["--keep_going", "--skip_incompatible_explicit_targets", f"--target_pattern_file={names}", *lint]
        # The downloads, with a second try. What fails here for another reason fails below again, with its test.
        retried(["bazel", "build", "--nobuild", *flags], workspace)
        code = subprocess.run(["bazel", "test", "--test_output=errors", f"--build_event_json_file={events}", *flags], cwd=workspace).returncode
        with open(events, encoding="utf-8") as lines:
            return code, *results((json.loads(line) for line in lines), tests)


def test(found):
    system = SYSTEMS[sys.platform]
    summary, stopped = [f"### Tool tests on {SPELLED[system]}"], False
    with open(KNOWN, encoding="utf-8") as text:
        everywhere = known(text.read(), system)
    for workspace, why in found.items():
        code, outcome, skipped = bazel_test(workspace, why)
        listed = {k[len(workspace):]: v for k, v in everywhere.items() if k.startswith(workspace + "//")}
        errors = judge(code, outcome, listed)
        stopped = stopped or bool(errors)
        old = [t for t in sorted(outcome) if not outcome[t].passed and t in listed and t not in errors]
        summary.append(f"- `{workspace}`: {sum(r.passed for r in outcome.values())} of {len(outcome)} tests passed, {len(old)} known failures.")
        summary += [f"  - `{t}` ({listed[t].failed} of {outcome[t].cases} cases): {listed[t].cause}" for t in old]
        if skipped:
            summary.append(f"  - {len(skipped)} tests do not fit {SPELLED[system]} and did not run: " + ", ".join(f"`{t}`" for t in skipped))
        if errors:
            summary += ["", *advice(system, workspace, errors, why)]
        for name, wrong in errors.items():
            because = f". It ran because {why[name]}. To repeat it: cd {workspace} && bazel test {name}. More in the summary of this run" if name else ""
            print(f"::error::On {SPELLED[system]}, {workspace}{name} {wrong}{because}.")
    summarize(summary)
    return 1 if stopped else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--changed", metavar="BASE")
    parser.add_argument("--which", nargs="+", metavar=("MODULE", "BASE"))
    parser.add_argument("--test", action="store_true")
    args = parser.parse_args()
    if args.test:
        return test(json.loads(os.environ["TESTS"]))
    if args.which:
        found = which(args.which[0], next(iter(args.which[1:]), ""))
        print("tests=" + (json.dumps(found) if found else ""))
        return 0
    paths = changed(args.changed)
    for module in WORKSPACES:
        print(f"{module}={'true' if of_module(module, paths) else 'false'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
