#!/usr/bin/env python3
"""Finds the cheap faults of a branch before it is pushed: one line for each, with its cure.

  ./check [BASE]    looks at the commits since BASE (default: origin/main) and runs only what their files need

It calls what the pull request and the merge queue run: the commit message policy, the hooks, the runner budget, the
ban-list lint, the analysis of every target, the documentation tests, the lists of runnable targets, format and lint of
the changed Dart files, and the small tests that a changed tool reaches. The gate of the merge queue (ci_gate.py) says
which jobs a change starts; a step that is a part of such a job runs, and the QUEUE lines at the end name the jobs and
what of them did not run here. It needs Linux or macOS, Bazel, prek and, for a changed workflow, yq and jq. The full
output of every step is in the git folder, in `check/`.
"""
import collections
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
import ci_gate  # noqa: E402
import tool_tests  # noqa: E402

# The workspaces of which a change is linted and tested here, the inner one first, and what in them is a workspace of
# its own or somebody else's code.
WORKSPACES = {"rules_dart/tools": "rules_dart", "rules_dart": "rules_dart", "rules_flutter": "rules_flutter"}
APART = re.compile(r"^rules_\w+/(e2e|dev|third_party)/|^rules_dart/tools/conformance/overlays/")
# The one workspace whose Dart code the analyzer does not see, in CI either: its .bazelrc asks for the format alone.
UNLINTED = "rules_dart/tools"
COLOUR = re.compile(r"\x1b\[[0-9;]*[mK]")
# What the analyzer writes for a finding; one that the baseline allows ends with `baselined (1/1)`.
FINDING = re.compile(r"^\w+ - \S+\.dart:\d+:\d+ - (?!.* - baselined \()")
UNFORMATTED = re.compile(r"^Changed (\S+\.dart)$")
REPAIR = "repair the file that it names"
# What the analysis of a module reads.
LOADED = re.compile(r"(\.bzl|(^|/)(BUILD|MODULE)\.bazel|MODULE\.bazel\.lock|/\.bazel(rc|version|ignore))$")
# The jobs of the merge queue that have a part here: the steps below that are this part, and what the queue does besides.
# Such a step runs when the gate starts its job. Every other job is named as not run here.
JOBS = {
    "dart-ci.yaml": {
        "test": (["ban-list lint", "every target of rules_dart/tools", "docs of rules_dart", "format and small tests in rules_dart/tools",
                  "format, lint and small tests in rules_dart"],
                 "the unit tests of the rules (`cd rules_dart && bazel test //dart/tests/...`), the end-to-end tests"),
        "mod-tidy": (["every target of rules_dart", "every branch of every select in rules_dart"], "`bazel mod tidy`"),
        "quick-d": (["runnable targets of rules_dart"], "the canaries, the last release of rules_flutter"),
    },
    "flutter-ci.yaml": {
        "unit-tests": (["docs of rules_flutter", "format, lint and small tests in rules_flutter"],
                       "the unit tests of the rules (`cd rules_flutter && bazel test //flutter/tests/...`), the refusals"),
        "quick": (["every target of rules_flutter"], "`bazel mod tidy`, the repository rules"),
        "e2e-linux-integration": (["runnable targets of rules_flutter"], "the end-to-end tests"),
    },
}


class Check:
    def __init__(self, base, logs):
        self.base, self.logs, self.faults, self.left, self.server = base, logs, 0, [], ""
        self.paths = tool_tests.changed(base)
        self.errors, self.ran = set(), {}  # the errors of Bazel that stand there already, {step: whether it found nothing}
        self.seen, self.documented = set(), set()  # the changed files that a step looked at, and that a documentation test reaches
        self.same = only_run(tool_tests.git_paths("diff", "--no-renames", "--name-only", "--diff-filter=M", base, "HEAD"))
        self.gate = ci_gate.load_json(ci_gate.MANIFEST), ci_gate.load_json(ci_gate.OWNERS)

    def queue(self, workflow, paths):
        """{job that the merge queue starts for these files: those that start it}"""
        plan = ci_gate.compute_plan(workflow, paths, *self.gate)
        return {job: paths if plan.full else [p for by in plan.reasons[job].values() for p in by] for job in plan.runs}

    def due(self, step):
        """Whether the queue starts a job that `step` is a part of, for a file of the modules, and for more than the text of Dart code."""
        paths = [p for p in self.paths if p.startswith("rules_") and p not in self.same]
        return any(job in self.queue(workflow, paths) for workflow, jobs in JOBS.items() for job, (parts, _) in jobs.items() if step in parts)

    def touched(self, pattern):
        return [p for p in self.paths if re.search(pattern, p)]

    def log(self, name):
        return os.path.join(self.logs, re.sub(r"\W+", "-", name) + ".log")

    def serve(self, workspace):
        """One Bazel server at a time: each of them and its workers keep their memory after the command."""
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
        print(f"FAULT {shorten(what.replace(ROOT + os.sep, '').strip().rstrip('.: '))}. Cure: {cure}", flush=True)

    def expect(self, name, command, cure, where="", pick=None):
        """When the command fails, a fault for each line that `pick` finds, or one with the cause."""
        code, lines = self.run(name, command, where)
        self.ran[name] = not code
        found = [m[1] for m in (re.search(pick, line) for line in lines) if m] if code and pick else []
        for what in dict.fromkeys(found):
            self.fault(f"{name}: {what}", cure)
        if code and not found:
            self.broken(name, lines, code, cure)
        return not code

    def broken(self, name, lines, code, cure):
        """The fault of a step that ended with an error: the first one of Bazel, for the others mostly follow from it."""
        self.ran[name] = False
        error = first_error(lines)
        what, below, more = error or (last(lines, code), [], 0)
        if error and what in self.errors:
            print(f"      | {name}: the same error as above", flush=True)
            return
        if error:
            self.errors.add(what)
            cure = REPAIR
        tool = re.search(r"([\w-]+)(?: is missing|: command not found)$", what)
        if tool:
            cure = f"install {tool[1]}"
        elif lost_download(lines):
            cure = "a download failed on the network: run `./check` again"
        self.fault(f"{name}: {what}", cure)
        for line in below + ([f"and {more} more, which mostly follow from it: {self.log(name)}"] if more else []):
            print(f"      | {shorten(line.replace(ROOT + os.sep, ''))}", flush=True)


def only_run(paths):
    """Those of the changed files, neither new nor gone, whose text Bazel does not load: the Dart files that no .bzl file names,
    for a module extension or a repository rule may read those."""
    named = set(re.findall(r'([^/:"]+\.dart)"', git("grep", "-h", '\\.dart"', "--", "*.bzl", fine=(0, 1))))
    return {p for p in paths if p.endswith(".dart") and os.path.basename(p) not in named}


def git(*command, fine=(0,)):
    """What git prints. Another exit code than those of `fine` ends the check: what git would have said is not known."""
    done = subprocess.run(["git", *command], cwd=ROOT, stdout=subprocess.PIPE, text=True)
    if done.returncode not in fine:
        sys.exit(f"check: `git {command[0]}` ended with {done.returncode}, so this check is not complete: run it again")
    return done.stdout.strip()


def shorten(text, limit=300):
    return text if len(text) <= limit else text[:limit] + " ..."


def lines_of(file):
    with open(file, encoding="utf-8", errors="replace") as text:
        return [COLOUR.sub("", line).rstrip() for line in text]


def first_error(lines):
    """(the first error of Bazel, the lines that belong to it, how many errors follow), or None"""
    errors = [at for at, line in enumerate(lines) if re.match(r"ERROR: (?!Analysis of|command |Build did|Evaluation of query)", line)]
    if not errors:
        return None
    what, rest = lines[errors[0]][len("ERROR: "):], lines[errors[0] + 1:]
    below = list(itertools.takewhile(lambda line: line.startswith((" ", "\t", "Error")), rest))
    if what.startswith("Traceback"):
        # The place in the file, and what is wrong there, come last.
        said = next((line for line in below if line.startswith("Error")), what)
        what, below = said, [line for line in below if line != said][-2:]
    return what, [line.strip() for line in below[:5]], len(errors) - 1


def lost_download(lines):
    """Whether a download failed on the network, as the retries of CI judge it."""
    return bool(subprocess.run(["bash", "-c", ". .github/scripts/ci_retry_on_fetch_failure.sh && fetch_network_error"], cwd=ROOT,
                               input="\n".join(lines), text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.strip())


def last(lines, code):
    return next((line for line in reversed(lines) if line), f"exit code {code}")


def messages(check):
    span = (check.base, "HEAD")
    check.expect("large files", ["bash", ".github/large_blobs.sh", *span], "take the file out of the commit that adds it")
    check.expect("upgrade entry", ["bash", ".github/upgrade_entry.sh", *span], "add the entry to docs/upgrading/unreleased in the same commit", pick=r"^([0-9a-f]{12} .*)")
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
    check.ran["hooks"] = not code
    for name, hook, repaired, what in failed:
        check.fault(f"hook {name}: {what}", "it repaired the files: look at `git diff` and commit" if repaired else
                    f"`prek run {hook} --from-ref {check.base[:12]} --to-ref HEAD` says more")
    if code and not failed:
        check.broken("hooks", lines, code, "the log says more")


def budget(check):
    # The pull request counts them for every change; all that they are counted from is in this folder.
    if check.touched(r"^\.github/"):
        check.seen.update(check.touched(r"^\.github/workflows/"))
        check.expect("runner budget", [".github/runner-budget.sh"], "give the job the concurrency group that the jobs beside it have", pick=r"^FAIL:? *(.*)")


def ban_list(check):
    # The queue runs it with a job of rules_dart, and the pull request when ci_scope.sh says so.
    code, _ = check.run("scope of the ban-list lint", ["bash", ".github/ci_scope.sh", "lint"], stdin="\n".join(check.paths) + "\n")
    if code or check.due("ban-list lint"):
        check.expect("ban-list lint", ["bazel", "run", "//inventory:lint"], "do what the rule asks; `-- --update-debt` only for debt that moved", "rules_dart/tools",
                     pick=r"^(\S+:\d+: \[.*)")


def analysis(check, workspace):
    """Whether the targets of the workspace load."""
    name, selects = f"every target of {workspace}", f"every branch of every select in {workspace}"
    if not check.due(name):
        return True
    check.seen.update(p for p in check.touched(LOADED.pattern) if p.startswith("rules_"))
    loads = check.expect(name, ["bazel", "build", "--nobuild", "--keep_going", "//..."], REPAIR, workspace)
    if loads and check.due(selects):
        check.expect(selects, ["bazel", "query", "--noshow_progress", "deps(//...)", "--output=label"], REPAIR, workspace)
    return loads


def docs(check, module):
    name = f"docs of {module}"  # the workspace of the tools has none
    if check.due(name):
        check.seen.update(check.touched(rf"^{module}/(docs/|README\.md$)"))
        check.expect(name, ["bazel", "test", "--test_output=errors", "//docs/..."], f"`cd {module} && bazel test --test_output=errors //docs/...` shows why", module,
                     pick=r"^(//docs\S*) .*(?:FAILED|TIMEOUT|NO STATUS)")


def runnable(check, module):
    name, lists = f"runnable targets of {module}", {"rules_dart": "registry.sh", "rules_flutter": "audit.tsv"}
    if check.due(name):
        check.seen.update(check.touched(rf"^{module}/e2e/run_home/"))
        check.expect(name, ["./run_home_test.sh", "--registry"], f"make the target private, or give it a line in {module}/e2e/run_home/{lists[module]}",
                     f"{module}/e2e/run_home", pick=r"^FAIL:? (?:unregistered runnable target: )?(.*)")


def targets(check):
    """The steps of each workspace. What follows a workspace that does not load would only repeat its error, so it waits."""
    for workspace in WORKSPACES:
        if not analysis(check, workspace):
            check.left.append(f"the other steps of {workspace}, and what comes after it of {', '.join(WORKSPACES)}: they wait until its targets load")
            return
        for step in (docs, dart, runnable):
            step(check, workspace)


def workspace_of(path):
    """The workspace whose lint and tests cover a file, or nothing."""
    return next((w for w in WORKSPACES if path.startswith(w + "/")), "") if not APART.match(path) else ""


def label(workspace, file):
    folder = os.path.dirname(file)
    while folder and not os.path.exists(os.path.join(ROOT, workspace, folder, "BUILD.bazel")):
        folder = os.path.dirname(folder)
    return f"//{folder}:{file[len(folder):].lstrip('/')}"


def asked(check, workspace, name, question):
    """The answer of a function of tool_tests.py that asks Bazel, or None and a fault."""
    print(f"      {name}", flush=True)
    check.serve(workspace)
    with open(check.log(name), "w", encoding="utf-8") as out, contextlib.redirect_stderr(out):
        try:
            return question()
        except SystemExit:
            pass
    check.broken(name, lines_of(check.log(name)), 1, "repair the BUILD file")
    return None


def users_of(lines):
    """{label: {(target that names it, its kind)}} from `bazel query --output=streamed_jsonproto`, also through a filegroup"""
    users = collections.defaultdict(set)
    for rule in (target["rule"] for target in map(json.loads, lines) if target["type"] == "RULE"):
        for used in rule.get("ruleInput", []):
            users[used].add((rule["name"], rule["ruleClass"]))
    direct = {file: set(by) for file, by in users.items()}
    for by in direct.values():
        for name, kind in list(by):
            if kind in ("filegroup", "alias"):
                by |= users.get(name, set())
    return direct


def linted(check, workspace):
    """The targets that name a changed Dart file of the workspace, and the documentation tests that reach one. A deleted
    file that a target still names is a fault."""
    mine = {p: label(workspace, p[len(workspace) + 1:]) for p in check.paths if workspace_of(p) == workspace}
    dart_files = {p: of for p, of in mine.items() if p.endswith(".dart") and os.path.exists(os.path.join(ROOT, p))}
    gone = {p: of for p, of in mine.items() if not os.path.exists(os.path.join(ROOT, p))}
    if not dart_files and not gone:
        return set()
    lines = asked(check, workspace, f"targets of the changed files in {workspace}", lambda: tool_tests.query(
        workspace, "//...:*", "--output=streamed_jsonproto", "--proto:output_rule_attrs=tags"))
    if lines is None:
        return set()
    users = users_of(lines)
    for path, of in gone.items():
        check.seen.add(path)
        if users.get(of):
            by = sorted(name for name, _ in users[of])
            check.fault(f"{path} is gone, but still named by {by[0]}{f' and {len(by) - 1} more' if len(by) > 1 else ''} in {workspace}", "take it out of the BUILD file, or bring it back")
    found = {path: {name for name, kind in users.get(of, ()) if kind.startswith(("dart_", "flutter_"))} for path, of in dart_files.items()}
    check.left += [f"format and lint of {path}: no Dart target of {workspace} names it" for path, by in found.items() if not by]
    if workspace == UNLINTED and dart_files:
        check.left.append(f"lint does not run for {workspace}, in CI either: {len(dart_files)} changed Dart files")
    check.seen.update(found)
    documentation, alone = tool_tests.tests_of(workspace, tool_tests.Graph(lines, ["//docs/..."]), [p[len(workspace) + 1:] for p in dart_files])
    check.documented.update(p for p in dart_files if p[len(workspace) + 1:] not in alone)
    return set(documentation).union(*found.values())


def reaching(check, workspace):
    """The tests of the tool folders that reach a changed tool."""
    files = tool_tests.of_module(WORKSPACES[workspace], check.paths).get(workspace, [])
    if files == []:
        return set()
    graph = asked(check, workspace, f"tests of the changed tools in {workspace}", lambda: tool_tests.graph_of(workspace))
    if graph is None or files is None:
        return set(graph.tests) if graph else set()
    tests, alone = tool_tests.tests_of(workspace, graph, files)
    check.seen.update(f"{workspace}/{file}" for file in files)
    check.left += [f"tests of {workspace}/{file}: no tool test reaches it" for file in alone if f"{workspace}/{file}" not in check.documented]
    return set(tests)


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
    name = f"format{'' if workspace == UNLINTED else ', lint'} and small tests in {workspace}"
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
    check.ran[name] = code in (0, 4) and not faults
    if code not in (0, 4) and not faults:
        check.broken(name, lines, code, REPAIR)
    if larger:
        check.left.append(f"{len(larger)} larger tests that the change reaches in {workspace}: {' '.join(larger)}")


def queue_lines(check):
    """What the merge queue starts for this change, and what of it ran here; (the lines, how many jobs ran in part, how many not)"""
    out, some, none = [], 0, 0
    for workflow in JOBS:
        parts, others = [], []
        for job in check.queue(workflow, check.paths):
            steps, rest = JOBS[workflow].get(job, ([], ""))
            if any(step in check.ran for step in steps):
                parts.append(f"{job} (not {', '.join([*(step for step in steps if step not in check.ran), rest])})")
            else:
                others.append(job)
        if parts:
            out.append(f"QUEUE {workflow}, a part ran here: {', '.join(parts)}")
        if others:
            out.append(f"QUEUE {workflow}, not run here: {', '.join(others)}")
        some, none = some + len(parts), none + len(others)
    return out, some, none


def main():
    if sys.platform == "win32":
        sys.exit("check: it does not run on Windows: use WSL, or push and read the checks of the pull request")
    if len(sys.argv) > 2 or sys.argv[1:2] in (["-h"], ["--help"]):
        sys.exit(__doc__)
    os.chdir(ROOT)
    missing = [tool for tool in ("bazel", "prek") if not shutil.which(tool)]
    if missing:
        sys.exit(f"check: {' and '.join(missing)} missing on the PATH; rules_dart's guide for contributors says how to install prek")
    asked = sys.argv[1] if len(sys.argv) == 2 else "origin/main"
    base, logs = git("merge-base", asked, "HEAD", fine=(0, 1, 128)), os.path.abspath(git("rev-parse", "--git-path", "check"))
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
    targets(check)
    hooks(check)
    # The end-to-end tests, which only the queue and main run.
    folders = sorted({m[1] for m in (re.match(r"(rules_\w+/e2e/[^/]+)/", p) for p in check.paths) if m})
    if folders:
        check.left.append(f"end-to-end tests with changed files, whole and not only the new step: {' '.join(folders)}")
    # What starts no job of the queue has nothing but the hooks there either.
    started = {p for workflow in JOBS for paths in check.queue(workflow, check.paths).values() for p in paths}
    alone = [p for p in check.paths if p in started - check.seen]
    if alone:
        check.left.append(f"besides the hooks no step is known to read {len(alone)} of the changed files: {' '.join(alone[:20])}{' ...' if len(alone) > 20 else ''}")
    for left in dict.fromkeys(check.left):
        print(f"LEFT  {left}")
    lines, some, none = queue_lines(check)
    print("\n".join(lines), end="\n" if lines else "")
    clean = ", ".join(name for name, good in check.ran.items() if good) or "no step"
    print(f"check: {f'{check.faults} fault' + 's' * (check.faults != 1) + '; ' if check.faults else ''}nothing found by: {clean}; "
          f"not run here: {none} jobs of the merge queue and the rest of {some} (QUEUE lines), real builds, other systems. Logs: {logs}")
    return 1 if check.faults else 0


if __name__ == "__main__":
    sys.exit(main())
