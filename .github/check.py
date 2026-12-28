#!/usr/bin/env python3
"""Finds the cheap faults of a branch before it is pushed: one line for each, with its cure.

  ./check [BASE]    looks at the commits since BASE (default: origin/main) and runs only what their files need

It calls what the pull request and the merge queue run: the commit message policy, the hooks, the runner budget, the
ban-list lint, the analysis of every target, the documentation tests, the lists of runnable targets, format and lint of
the changed Dart files, and the small tests that a changed tool reaches. What it leaves to them stands in its last
lines. It needs Bazel, prek and, for a changed workflow, yq and jq. The full output of every step is in the git folder,
in `check/`.
"""
import contextlib
import itertools
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import tool_tests  # noqa: E402

# The workspaces of which a change is linted and tested here, the inner one first, and what in them is a workspace of
# its own or somebody else's code.
WORKSPACES = {"rules_dart/tools": "rules_dart", "rules_dart": "rules_dart", "rules_flutter": "rules_flutter"}
APART = re.compile(r"^rules_\w+/(e2e|dev|third_party)/|^rules_dart/tools/conformance/overlays/")
COLOUR = re.compile(r"\x1b\[[0-9;]*[mK]")
# What the analyzer writes for a finding; one that the baseline allows ends with `baselined (1/1)`.
FINDING = re.compile(r"^\w+ - \S+\.dart:\d+:\d+ - (?!.* - baselined \()")
UNFORMATTED = re.compile(r"^Changed (\S+\.dart)$")
STARLARK = re.compile(r"(\.bzl|(^|/)BUILD\.bazel)$")


class Check:
    def __init__(self, base, logs):
        self.base, self.logs, self.faults, self.left, self.server = base, logs, 0, [], ""
        self.paths = tool_tests.changed(base)

    def touched(self, pattern):
        return [p for p in self.paths if re.search(pattern, p)]

    def log(self, name):
        return os.path.join(self.logs, re.sub(r"\W+", "-", name) + ".log")

    def serve(self, workspace):
        """One Bazel server at a time: three of them with their workers are too much for a machine with 16 GB."""
        if self.server and self.server != workspace:
            subprocess.run(["bazel", "shutdown"], cwd=os.path.join(ROOT, self.server), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.server = workspace

    def run(self, name, command, where="", stdin=""):
        """(the exit code, the lines) of a command. Without a pager: prek gives a hook a terminal, and it waits for a key."""
        print(f"      {name}", flush=True)
        if command[0] in ("bazel", "./run_home_test.sh"):
            self.serve(where)
        try:
            with open(self.log(name), "w", encoding="utf-8") as out:
                code = subprocess.run(command, cwd=os.path.join(ROOT, where), input=stdin, text=True, stdout=out, stderr=subprocess.STDOUT,
                                      env={**os.environ, "GIT_PAGER": "cat", "PAGER": "cat"}).returncode
        except FileNotFoundError as error:
            return 127, [f"{error.filename} is missing"]
        return code, lines_of(self.log(name))

    def fault(self, what, cure):
        self.faults += 1
        print(f"FAULT {shorten(what.strip().rstrip('.: '))}. Cure: {cure}", flush=True)

    def expect(self, name, command, cure, where="", pick=None):
        """When the command fails, a fault for each line that `pick` finds, or one with the end of its output."""
        code, lines = self.run(name, command, where)
        if code:
            found = [m[1] for m in (re.search(pick, line) for line in lines) if m] if pick else []
            for what in dict.fromkeys(found or [last(lines, code)]):
                self.fault(f"{name}: {what}", cure)


def git(*command):
    return subprocess.run(["git", *command], cwd=ROOT, stdout=subprocess.PIPE, text=True).stdout.strip()


def shorten(text, limit=300):
    return text if len(text) <= limit else text[:limit] + " ..."


def lines_of(file):
    with open(file, encoding="utf-8", errors="replace") as text:
        return [COLOUR.sub("", line).rstrip() for line in text]


def last(lines, code):
    return next((line for line in reversed(lines) if line), f"exit code {code}")


def messages(check):
    span = (check.base, "HEAD")
    check.expect("large files", ["bash", ".github/large_blobs.sh", *span], "take the file out of the commit that adds it")
    check.expect("upgrade entry", ["bash", ".github/upgrade_entry.sh", *span], "add the entry to docs/upgrading.md in the same commit", pick=r"^([0-9a-f]{12} .*)")
    if git("rev-parse", "--is-shallow-repository") == "true":
        check.left.append("API lines gone since the last release: this clone lacks the history (`git fetch --unshallow --tags`)")
    else:
        check.expect("removed API", ["python3", "-I", "docs/api_release_check.py", "--check", "--base", check.base, "--head", "HEAD"],
                     "bring the line back, or mark the commit as breaking (`!`)")
    check.expect("commit messages", ["bazel", "run", "//changelog:check", "--", "--range", f"{check.base}..HEAD"],
                 "`git commit --amend`; the policy is in rules_dart/AGENTS.md, \"Changelog\"", "rules_dart/tools")


def failed_hooks(lines):
    """[(name, id, whether it changed files, what it says)] of the hooks that failed, from the output of prek"""
    out = []
    for at, line in enumerate(lines):
        name = re.match(r"\s*(\S.*?)\.{3,}.*Failed$", line)
        if name:
            # `  - hook id: x` and more such lines, then its output, which stands further to the right.
            told = list(itertools.takewhile(lambda text: not text or text.startswith(("  - ", "    ")), lines[at + 1:]))
            facts, said = [t for t in told if t.startswith("  - ")], [t.strip() for t in told if t.startswith("    ")]
            what = next((t for t in said if re.search(r"\S+:\d+: |^FAIL|[Ee]rror:", t)), next(iter(said), ""))
            out.append((name[1], re.search(r"hook id: (\S+)|$", " ".join(facts))[1], any("files were modified" in f for f in facts), what))
    return out


def hooks(check):
    code, lines = check.run("hooks", ["prek", "run", "--color=never", "--from-ref", check.base, "--to-ref", "HEAD"])
    failed = failed_hooks(lines)
    for name, hook, repaired, what in failed:
        check.fault(f"hook {name}: {what}", "it repaired the files: look at `git diff` and commit" if repaired else
                    f"`prek run {hook} --from-ref {check.base[:12]} --to-ref HEAD` says more")
    if code and not failed:
        check.fault(f"hooks: {last(lines, code)}", "the log says more")


def budget(check):
    if check.touched(r"^\.github/"):
        check.expect("runner budget", [".github/runner-budget.sh"], "give the job the concurrency group that the jobs beside it have", pick=r"^FAIL:? *(.*)")


def ban_list(check):
    code, _ = check.run("scope of the ban-list lint", ["bash", ".github/ci_scope.sh", "lint"], stdin="\n".join(check.paths) + "\n")
    if code:
        check.expect("ban-list lint", ["bazel", "run", "//inventory:lint"], "do what the rule asks; `-- --update-debt` only for debt that moved", "rules_dart/tools",
                     pick=r"^(\S+:\d+: \[.*)")


def analysis(check, workspace):
    if [p for p in check.paths if workspace_of(p) == workspace and STARLARK.search(p)]:
        check.expect(f"every target of {workspace}", ["bazel", "build", "--nobuild", "--keep_going", "//..."],
                     "repair the BUILD or .bzl file that it names", workspace, pick=r"^ERROR: (?!Analysis of|command)(.*)")


def docs(check, module):
    if module in ("rules_dart", "rules_flutter") and check.touched(rf"^{module}/(docs/|README\.md$|(?!e2e/|tests/|dev/|tools/).*\.bzl$)"):
        check.expect(f"docs of {module}", ["bazel", "test", "--test_output=errors", "//docs/..."],
                     f"`cd {module} && bazel run //docs:render_api_docs`, then `python3 -I docs/public_api_test.py --update` at the root", module,
                     pick=r"^(//docs\S*) .*(?:FAILED|TIMEOUT|NO STATUS)")


def runnable(check):
    for module, lists in (("rules_dart", "registry.sh"), ("rules_flutter", "audit.tsv")):
        if [p for p in check.touched(rf"^{module}/(?!e2e/|tests/|dev/|tools/)") if STARLARK.search(p)] or check.touched(f"^{module}/e2e/run_home/"):
            check.expect(f"runnable targets of {module}", ["./run_home_test.sh", "--registry"],
                         f"make the target private, or give it a line in {module}/e2e/run_home/{lists}", f"{module}/e2e/run_home",
                         pick=r"^(?:FAIL:? (?:unregistered runnable target: )?|ERROR: )(.*)")


def workspace_of(path):
    """The workspace whose lint and tests cover a file, or nothing."""
    return next((w for w in WORKSPACES if path.startswith(w + "/")), "") if not APART.match(path) else ""


def label(workspace, file):
    folder = os.path.dirname(file)
    while folder and not os.path.exists(os.path.join(ROOT, workspace, folder, "BUILD.bazel")):
        folder = os.path.dirname(folder)
    return f"//{folder}:{file[len(folder):].lstrip('/')}"


def linted(check, workspace):
    """The targets that name a changed Dart file of the workspace."""
    files = [p[len(workspace) + 1:] for p in check.paths if p.endswith(".dart") and workspace_of(p) == workspace and os.path.exists(os.path.join(ROOT, p))]
    if not files:
        return set()
    sources = " ".join(f'"{label(workspace, f)}"' for f in files)
    code, lines = check.run(f"targets of the changed Dart files in {workspace}", [
        "bazel", "query", "--keep_going", "--noshow_progress", f'kind("(dart|flutter)_.* rule", same_pkg_direct_rdeps(set({sources})))'], workspace)
    unnamed = [m[1] for m in (re.search(r"no such target '(\S+)'", line) for line in lines) if m]
    check.left += [f"format and lint of {workspace}{name}: no target of its package names it" for name in dict.fromkeys(unnamed)]
    if code and not unnamed:
        check.fault(f"targets of {workspace}: {last(lines, code)}", "repair the BUILD file")
    return {line for line in lines if line.startswith("//")}


def reaching(check, workspace):
    """The tests of the tool folders that reach a changed tool."""
    files = tool_tests.of_module(WORKSPACES[workspace], check.paths).get(workspace, [])
    if files == []:
        return set()
    name = f"tests of the changed tools in {workspace}"
    print(f"      {name}", flush=True)
    check.serve(workspace)
    with open(check.log(name), "w", encoding="utf-8") as out, contextlib.redirect_stderr(out):
        try:
            graph = tool_tests.graph_of(workspace)
            return set(graph.tests if files is None else tool_tests.tests_of(workspace, graph, files)[0])
        except SystemExit:
            pass
    check.fault(f"{name}: {next((e for e in lines_of(check.log(name)) if e.startswith('ERROR')), 'the query failed')}", "repair the BUILD file")
    return set()


def faults_of(events, workspace, read_file):
    """([(what failed, its cure)], the tests that did not run for their size) from Bazel's events."""
    faults, sizes, ran = [], {}, set()
    for event in events:
        of = event.get("id", {})
        if "targetConfigured" in of and event.get("configured", {}).get("testSize"):
            sizes[of["targetConfigured"]["label"]] = event["configured"]["testSize"]
        elif "testSummary" in event:
            test = of["testSummary"]["label"]
            ran.add(test)
            if event["testSummary"].get("overallStatus") not in ("PASSED", "FLAKY"):
                faults.append((f"{workspace}{test} failed", f"`cd {workspace} && bazel test --test_output=errors {test}` shows why"))
        elif "action" in event and not event["action"].get("success"):
            action, target = event["action"], of["actionCompleted"].get("label", "")
            said = [line.strip() for name in ("stdout", "stderr") for line in COLOUR.sub("", read_file(action.get(name, {}).get("uri", ""))).splitlines()]
            again = f"`cd {workspace} && bazel test {target}` checks it again"
            found = [(f"lint: {line}", f"repair it; {again}") for line in said if FINDING.search(line)]
            found += [(f"format: {workspace}/{m[1]}", f'`cd {workspace} && bazel run @rules_dart//dart:dart -- format "$PWD/{m[1]}"`') for m in map(UNFORMATTED.match, said) if m]
            faults += found or [(f"{action.get('type', 'action')} of {workspace}{target}: {next((line for line in said if line), 'no output')}", again)]
    # Two targets can hold the same file.
    faults = list({what: (what, cure) for what, cure in reversed(faults)}.values())[::-1]
    return faults, sorted(test for test, size in sizes.items() if size != "SMALL" and test not in ran)


def dart(check, workspace):
    """Format and lint of every target with a changed Dart file, and the small tests that a changed tool reaches."""
    targets = linted(check, workspace) | reaching(check, workspace)
    if not targets:
        return
    name = f"format, lint and small tests in {workspace}"
    names, events = check.log(f"{name} targets"), check.log(f"{name} events")
    with open(names, "w", encoding="utf-8") as out:
        out.write("\n".join(sorted(targets)))
    code, lines = check.run(f"{name} ({len(targets)} targets)", [
        "bazel", "test", "--keep_going", "--nobuild_tests_only", "--skip_incompatible_explicit_targets",
        "--test_size_filters=small", "--worker_quit_after_build",
        f"--target_pattern_file={names}", f"--build_event_json_file={events}"], workspace)
    faults, larger = [], []
    if os.path.exists(events):
        with open(events, encoding="utf-8") as text:
            faults, larger = faults_of(map(json.loads, text), workspace, tool_tests.read)
    for fault in faults:
        check.fault(*fault)
    # 4: built and linted, but no small test among them.
    if code not in (0, 4) and not faults:
        check.fault(f"{name}: {next((line for line in lines if line.startswith('ERROR')), last(lines, code))}", "repair it")
    if larger:
        check.left.append(f"{len(larger)} larger tests that the change reaches in {workspace}: {' '.join(larger)}")


def main():
    if len(sys.argv) > 2 or sys.argv[1:2] in (["-h"], ["--help"]):
        sys.exit(__doc__)
    os.chdir(ROOT)
    missing = [tool for tool in ("bazel", "prek") if not shutil.which(tool)]
    if missing:
        sys.exit(f"check: {' and '.join(missing)} missing on the PATH; rules_dart's guide for contributors says how to install prek")
    asked = sys.argv[1] if len(sys.argv) == 2 else "origin/main"
    base, logs = git("merge-base", asked, "HEAD"), os.path.abspath(git("rev-parse", "--git-path", "check"))
    if not base:
        sys.exit(f"check: {asked} and HEAD have no common commit here: fetch it first")
    shutil.rmtree(logs, ignore_errors=True)
    os.makedirs(logs)
    check = Check(base, logs)
    if not check.paths:
        sys.exit(f"check: no commit changes a file since {asked}")
    print(f"check: {len(check.paths)} changed files since {base[:12]}")
    if git("status", "--porcelain"):
        check.fault("there are changes that no commit holds, and the push leaves them out", "commit them, or `git stash -u`")
    for step in (messages, budget, ban_list):
        step(check)
    for workspace in WORKSPACES:
        for step in (analysis, docs, dart):
            step(check, workspace)
    runnable(check)
    hooks(check)
    # The end-to-end tests, which only the queue and main run.
    folders = sorted({m[1] for m in (re.match(r"(rules_\w+/e2e/[^/]+)/", p) for p in check.paths) if m})
    if folders:
        check.left.append(f"end-to-end tests with changed files, whole and not only the new step: {' '.join(folders)}")
    for left in dict.fromkeys(check.left):
        print(f"LEFT  {left}")
    print(f"check: {check.faults or 'no'} fault{'' if check.faults == 1 else 's'}. Not looked at: other systems than this one, rules in a real build. Logs: {logs}")
    return 1 if check.faults else 0


if __name__ == "__main__":
    sys.exit(main())
