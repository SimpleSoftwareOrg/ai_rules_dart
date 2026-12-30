"""Tests of ci_select.py and ci-inputs.json: the manifest agrees with the workflows, changes that could break a job start it,
harmless ones do not, and only real runs on trusted commits are proofs. Offline; needs PyYAML for the first part."""
import ast
import contextlib
import datetime
import fnmatch
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ci_select as s  # noqa: E402

DART, FLUTTER = s.FILES
ALL = ["*"]
# The copies of the selection that decide: main's at the base of a merge group, else the first parent's.
TRUSTED = "TRUSTED: ${{ github.event.merge_group.base_sha || 'HEAD^1' }}"
BAZEL = ["*", "-ops tests*"]  # every job that starts Bazel: the operator's tests read only their own folder
NONE = []


class Planted(s.Git):
    """The index of this checkout with some files changed: {path: new text, None for gone, or a function of the old text}."""

    def __init__(self, root=s.ROOT):
        super().__init__(root)
        self.base = {}
        for line in self("ls-files", "-s", "-z").split("\0"):
            if line:
                meta, path = line.split("\t", 1)
                mode, blob, _ = meta.split()
                self.base[path] = f"{mode} {blob}"
        self.trees, self.texts = {"now": self.base}, {}

    def plant(self, name, changes):
        files = dict(self.base)
        for path, change in changes.items():
            if change is None:
                del files[path]  # a KeyError: the planted change names a file that is gone
                continue
            text = change(self.text(files[path].split()[1])) if callable(change) else change
            blob = s.digest(text)
            self.texts[blob] = text
            files[path] = f"{files.get(path, '100644 ').split()[0]} {blob}"
            assert files[path] != self.base.get(path), f"{name}: {path} is not changed"
        self.trees[name] = files

    def files(self, tree):
        return self.trees[tree]

    def load(self, blobs):
        super().load(blob for blob in blobs if blob not in self.texts)

    def text(self, blob):
        return self.texts[blob] if blob in self.texts else super().text(blob)


def add(text="# planted\n"):
    return lambda old: old + text


def swap(old, new):
    def change(text):
        assert old in text, f"'{old}' is gone: plant another change"
        return text.replace(old, new, 1)

    return change


def in_job(job, new):
    """A change in the steps of one job of a workflow file."""
    return lambda text: re.sub(rf"(?ms)(^  {job}:\n.*?^    steps:[^\n]*\n)", lambda m: m[1] + new, text, count=1)


# (what, {path: change}, the jobs of Dart CI that must run, those of Flutter CI). Written by hand from what the jobs do, not from
# the manifest. A pattern is a job name with `*`.
BREAKING = [
    ("a rule's .bzl", {"rules_dart/dart/private/dart_library.bzl": add()}, BAZEL, BAZEL),
    ("a rule's .bzl, gone", {"rules_dart/dart/private/dart_test.bzl": None}, BAZEL, BAZEL),
    ("a new file in the rules", {"rules_dart/dart/private/planted.bzl": "x = 1\n"}, BAZEL, BAZEL),
    ("a Flutter rule's .bzl", {"rules_flutter/flutter/private/versions.bzl": add()}, NONE, BAZEL),
    ("the Dart toolchain's versions", {"rules_dart/dart/private/versions.bzl": add()}, BAZEL, BAZEL),
    ("the Bazel version", {"rules_dart/.bazelversion": add("\n")}, BAZEL, BAZEL),
    ("the Bazel version of Flutter", {"rules_flutter/.bazelversion": add("\n")}, NONE, ALL),
    ("a lock file of the module", {"rules_dart/MODULE.bazel.lock": add("\n")}, ALL, ALL),
    ("the module file", {"rules_flutter/MODULE.bazel": add()}, NONE, ALL),
    ("the module file of rules_dart", {"rules_dart/MODULE.bazel": add()}, ALL, ALL),
    ("the settings of a workspace", {"rules_dart/.bazelrc": add()}, ALL, ALL),
    ("the settings of the Flutter workspace", {"rules_flutter/.bazelrc": add()}, NONE, ALL),
    ("a lock file of an e2e workspace", {"rules_dart/e2e/hello_world/MODULE.bazel.lock": add("\n")}, ["test (ubuntu-latest, shard 18)", "test (windows-latest, shard 21)", "e2e-floor (shard 8)", "quick-b*", "quick-e*"], NONE),
    ("the spec of an e2e workspace", {"rules_dart/e2e/gazelle/e2e.yaml": add()}, ["test (ubuntu-latest, shard 8)", "test (ubuntu-latest, shard 9)", "test (windows-latest, shard 2)", "test (windows-latest, shard 18)", "e2e-floor (shard 3)", "e2e-floor (shard 9)"], NONE),
    ("a workspace that only shard 3 builds", {"rules_dart/e2e/pub_fetch_powershell/MODULE.bazel": add()}, ["test (windows-latest, shard 3)", "test (ubuntu-latest, shard 3)"], NONE),
    ("the fixture a quick check expects to fail", {"rules_dart/dart/tests/lint_baseline_fixture/BUILD.bazel": add()}, ["quick-c*"], NONE),
    ("the test of the runfiles library, which the coverage check measures", {"rules_dart/dart/runfiles/test/runfiles_test.dart": add("//\n")}, ["quick-f*"], NONE),
    ("a package of rules_dart that the script of run_home queries", {"rules_dart/gazelle/dart/BUILD.bazel": add()}, ["quick-d*"], NONE),
    ("the Gazelle plugin that an e2e workspace builds", {"rules_dart/gazelle/dart/BUILD.bazel": add()}, ["test (ubuntu-latest, shard 16)", "test (ubuntu-latest, shard 17)", "test (windows-latest, shard 9)", "test (windows-latest, shard 22)", "e2e-floor (shard 1)", "e2e-floor (shard 10)"], NONE),
    ("the floor table that min_versions reads", {"rules_flutter/flutter/tests/dependency_floors.json": add("\n")}, NONE, ["E2E Linux integration (min_versions, run_home)"]),
    ("the iOS runner that pub_scc builds", {"rules_flutter/flutter/private/runners/ios/AppDelegate.swift": add("//\n")}, NONE, ["E2E Linux examples (cross_compile_example, pub_scc)"]),
    ("the test of the performance notes", {"rules_flutter/ai-docs/performance/ios_spm_vs_stock_test.dart": add("//\n")}, NONE, ["Unit tests (part 1)", "Quick checks*"]),
    ("the Windows app", {"rules_flutter/e2e/windows_example/BUILD.bazel": add()}, NONE, ["E2E (windows_example, windows-latest)"]),
    ("a file only a failure step reads", {"rules_dart/e2e/digest_mismatch/MODULE.bazel": add()}, ["quick-a*"], NONE),
    ("the Apple rules", {"rules_flutter/flutter/private/apple_model/planted.dart": "x\n"}, NONE, ["Unit tests*", "E2E Linux small (apple)", "E2E Linux small (apple_pin)", "Quick checks*"]),
    ("a Dart tool of the rules", {"rules_dart/dart/private/tools/BUILD.bazel": add()}, BAZEL, BAZEL),
    ("a test that trains the runner of every test", {"rules_dart/dart/private/tools/runner_training_test.dart": add("//\n")}, BAZEL, BAZEL),
    ("the test of a Dart tool", {"rules_dart/dart/private/tools/module_compiler_test.dart": add("//\n")}, ["test (ubuntu-latest, shard 12)", "test (windows-latest, shard 12)", "flake-sweep (part 3)"], NONE),
    ("the runner of the e2e specs", {"rules_dart/tools/e2e_runner/BUILD.bazel": add()}, BAZEL, BAZEL),
    ("a tool of rules_dart/tools", {"rules_dart/tools/inventory/BUILD.bazel": add()}, ["test (ubuntu-latest, shard 6)", "test (windows-latest, shard 17)"], NONE),
    ("a tool of rules_flutter", {"rules_flutter/tools/flutter_dev/BUILD.bazel": add()}, NONE, ["Unit tests*", "Quick checks*", "E2E Linux Android (gradle models 6)"]),
    ("a generated file", {"rules_flutter/e2e/android_modules/android_model.json": add("\n")}, NONE, BAZEL),
    ("a generated model of Swift packages", {"rules_flutter/e2e/swiftpm_model_reader/BUILD.bazel": add()}, NONE, ["E2E Linux small (apple)"]),
    ("a test's data", {"rules_dart/dart/tests/package_files_fixture/BUILD.bazel": add()}, ["test (ubuntu-latest, shard 1)", "test (ubuntu-latest, shard 15)", "test (windows-latest, shard 15)", "flake-sweep (part 6)", "mod-tidy"], NONE),
    ("a Flutter test's data", {"rules_flutter/tests/planted/BUILD.bazel": "x\n"}, NONE, ["Unit tests*", "Flake sweep*"]),
    ("the data of the linter's tests", {"rules_dart/dev/testdata/planted/a.dart": "x\n"}, ["test (ubuntu-latest, shard 2)", "test (windows-latest, shard 16)"], NONE),
    ("the Gazelle plugin", {"rules_dart/gazelle/dart/BUILD.bazel": add()}, ["test (ubuntu-latest, shard 8)", "test (windows-latest, shard 2)", "e2e-floor (shard 3)", "mod-tidy", "test (ubuntu-latest, shard 1)", "test (windows-latest, shard 1)", "flake-sweep (part 1)"], NONE),
    ("a shared script of CI", {".github/scripts/ci_retry_on_fetch_failure.sh": add()}, ["test (*", "e2e-floor*", "flake-sweep*"], ["Unit tests*", "E2E Linux small*", "E2E (*"]),
    ("the script that turns the sandbox on", {"rules_dart/.github/scripts/enable_linux_sandbox.sh": add()}, ["test (ubuntu-latest*", "quick-*", "mod-tidy"], NONE),
    ("a script that another script starts", {".github/scripts/ci_remote_cache.sh": add()}, ["test (*"], ["E2E Linux Android*"]),
    ("an action", {"rules_flutter/.github/actions/android-ndk/install.sh": add()}, NONE, ["E2E Linux Android*", "E2E (hello_world android, windows-latest)"]),
    ("a workflow that only the operator's tests read", {".github/workflows/dart-full.yaml": add()}, ["ops tests*"], NONE),
    ("an action, for the operator's tests", {"rules_flutter/.github/actions/free-disk/action.yaml": add()}, ["ops tests*"], NONE),
    # A change of a CI workflow file starts every job of both.
    ("a step of one job", {f".github/workflows/{DART}": in_job("mod-tidy", "      - run: exit 1\n")}, ALL, ALL),
    ("a step of one Flutter job", {f".github/workflows/{FLUTTER}": in_job("e2e-windows", "      - run: exit 1\n")}, ALL, ALL),
    ("a step that jobs share by an anchor", {f".github/workflows/{DART}": in_job("test", "      - run: exit 1\n")}, ALL, ALL),
    ("a line that only looks like a comment", {f".github/workflows/{DART}": in_job("mod-tidy", "      - run: &x |\n          # planted\n")}, ALL, ALL),
    ("the head of a workflow", {f".github/workflows/{DART}": lambda t: t.replace("\njobs:\n", "\nenv2: {X: 1}\njobs:\n", 1)}, ALL, ALL),
    ("the plan job", {f".github/workflows/{FLUTTER}": in_job("changes", "      - run: exit 1\n")}, ALL, ALL),
    ("the conclusion", {f".github/workflows/{DART}": in_job("conclusion", "      - run: exit 1\n")}, ALL, ALL),
    ("the script of the plan", {".github/workflows/push_skip.sh": add("exit 0\n")}, ALL, ALL),
    ("the selection itself", {".github/ci_select.py": add("x = 1\n")}, ALL, ALL),
    ("the manifest itself", {".github/ci-inputs.json": add("\n")}, ALL, ALL),
    ("a new script that no job names", {".github/scripts/planted.sh": "exit 1\n"}, ALL, ALL),
    ("a new top-level file", {"planted.bzl": "x\n"}, ALL, ALL),
    ("a new module", {"rules_new/MODULE.bazel": "x\n"}, ALL, ALL),
    ("the attributes of git", {".gitattributes": add()}, ALL, ALL),
    ("a file becomes a text with another case", {"rules_dart/dart/tests/BUILD.bazel": None, "rules_dart/dart/tests/BUILD": "x\n"}, ["test (ubuntu-latest, shard 11)", "test (windows-latest, shard 19)"], NONE),
]
# The same, but the lists are the jobs that may run at most.
HARMLESS = [
    ("notes", {"docs/planted.md": "x\n"}, NONE, NONE),
    ("notes of a module", {"rules_dart/ai-docs/planted.md": "x\n"}, NONE, NONE),
    ("the readme", {"README.md": add("\n")}, NONE, NONE),
    ("the docs of a module", {"rules_dart/docs/planted.md": "x\n", "rules_flutter/docs/planted.md": "x\n"}, NONE, NONE),
    ("the settings of the hooks, which a job of their own runs every time", {".pre-commit-config.yaml": add(), "rules_dart/.typos.toml": add()}, NONE, NONE),
    ("the test of a Dart tool", {"rules_dart/dart/private/tools/module_compiler_test.dart": add("//\n")}, ["test (*shard 1)", "test (*shard 1[0-9])", "test (*shard 2[0-9])", "flake-sweep*", "mod-tidy", "quick-*"], NONE),
    ("the test of the runner of the e2e specs", {"rules_dart/tools/e2e_runner/test/spec_test.dart": add("//\n")}, ["test (ubuntu-latest, shard 1)", "test (ubuntu-latest, shard 6)", "test (windows-latest, shard 17)", "quick-e*"], ["Quick checks*"]),
    ("the operator's files", {"ops/planted.sh": "x\n"}, ["ops tests*"], NONE),
    ("an agent's rules", {".github/agents/policy.md": add("\n")}, ["ops tests*"], NONE),
    ("an e2e workspace of Flutter", {"rules_flutter/e2e/web_example/BUILD.bazel": add()}, NONE, ["E2E Linux small (web*", "Quick checks*"]),
    ("a Flutter rule", {"rules_flutter/flutter/private/versions.bzl": add()}, NONE, BAZEL),
    ("an e2e workspace of Dart", {"rules_dart/e2e/coverage/BUILD.bazel": add()}, ["quick-f*", "test (ubuntu-latest, shard 6)", "test (windows-latest, shard 17)"], NONE),
    ("a comment in a workflow", {f".github/workflows/{DART}": lambda t: t.replace("\njobs:\n", "\n# planted\njobs:\n  # planted\n", 1)}, ["ops tests*"], NONE),
    ("a test's data", {"rules_dart/dart/tests/planted/a.dart": "x\n"}, ["test (*shard 1)", "test (*shard 1[0-9])", "test (*shard 2[0-9])", "flake-sweep*", "mod-tidy", "quick-*"], NONE),
]


def names(git, inputs, tree, workflow):
    return {part for part in inputs.manifest["parts"][workflow] if inputs.fingerprint(tree, workflow, part) != inputs.fingerprint("now", workflow, part)}


def planted_changes():
    git, problems = Planted(), []
    inputs = s.Inputs(git, manifest())
    parts = inputs.manifest["parts"]
    for kind, plants in (("breaking", BREAKING), ("harmless", HARMLESS)):
        for what, changes, *wanted in plants:
            name = f"{kind}: {what}"
            git.plant(name, changes)
            for workflow, patterns in zip(s.FILES, wanted):
                ran = names(git, inputs, name, workflow)
                hit = {p for p in parts[workflow] if any(fnmatch.fnmatchcase(p, w) for w in patterns) and not any(fnmatch.fnmatchcase(p, w[1:]) for w in patterns)}
                unused = [w for w in patterns if w[0] != "-" and not any(fnmatch.fnmatchcase(p, w) for p in parts[workflow])]
                if unused:
                    problems.append(f"{name}: no job of {workflow} is called {unused}")
                if kind == "breaking" and hit - ran:
                    problems.append(f"{name}: MISSED by {workflow}: {sorted(hit - ran)}")
                ran.discard("ban-list-lint")  # reads every file
                if kind == "harmless" and ran - hit:
                    problems.append(f"{name}: {workflow} runs for nothing: {sorted(ran - hit)}")
    return problems


def manifest():
    with open(os.path.join(s.ROOT, s.MANIFEST), encoding="utf-8") as file:
        return json.load(file)


def manifest_problems():
    import runner_slots
    import yaml

    git, data, problems = Planted(), manifest(), []
    inputs = s.Inputs(git, data)
    paths = list(git.base)
    areas = {inputs.area(p) for p in paths}
    for number, (pattern, _) in enumerate(inputs.rules):
        if not any(inputs_rule(inputs, p) == number for p in paths):
            problems.append(f"the rule {data['rules'][number]} matches no file")
    # What each part reads through Bazel (its targets, their files, the .bzl files they use), part by part.
    import ci_select_reads

    graph = ci_select_reads.graph_of(s.ROOT, git.base)
    by_hand = data.get("by_hand", {})
    for workflow, part, area, path, chain in ci_select_reads.lacking(graph, inputs, runner_slots.load(), data["parts"], {DART: "dart", FLUTTER: "flutter"}, by_hand):
        through = " <- ".join(":".join(str(x) for x in node[1:3] if x) for node in chain[1:4])
        problems.append(f"{workflow}: {part} reads {path}{' through ' + through if through else ''}, and does not declare '{area}'")
    problems += ci_select_reads.hand_problems(graph.unresolved(), by_hand)
    # A test next to the tools counts as a test's file only while nothing but its own test target names it.
    own = [os.path.basename(p) for p in paths if p.startswith("rules_dart/dart/private/tools/") and p.endswith("_test.dart") and inputs.area(p) == "dart:tests"]
    for path in [p for p in paths if p.startswith("rules_dart/") and p.endswith((".bazel", ".bzl"))]:
        for line in git.text(git.base[path].split()[1]).splitlines():
            if not re.match(r"\s*(#|main = |srcs = |test = )", line):
                problems += [f"{path} names {name} outside its own test: give it to dart:core in ci-inputs.json" for name in own if f'"{name}"' in line or f':{name}"' in line]
    workflows = runner_slots.load()
    problems += [f"the pattern {p} of `everything` matches no file" for w in s.FILES for p in data["everything"][w] if not any(s.Inputs.pattern(p).fullmatch(x) for x in paths)]
    for workflow in s.FILES:
        jobs = workflows[workflow]["jobs"]
        mine = sorted({j["job"] for j in data["parts"][workflow].values()})
        for job_id in mine:
            condition = str(jobs[job_id].get("if", ""))
            if not (condition.startswith("(") and condition.endswith(") && " + s.CLAUSE.format(job_id))):
                problems.append(f"{workflow}: {job_id}: its `if` must be `(...) && {s.CLAUSE.format(job_id)}`")
        text = s.blocks(open(os.path.join(s.HERE, "workflows", workflow), encoding="utf-8").read())[1]
        for job, wanted in (("changes", [f"--plan {workflow}", TRUSTED, 'git show "$TRUSTED:.github/ci_select.py"', 'git show "$TRUSTED:.github/ci-inputs.json"', "skip: ${{ steps.select.outputs.skip || '[]' }}", "planned: ${{ steps.select.outputs.planned }}", "github.event_name == 'pull_request' || github.event_name == 'merge_group' || github.event_name == 'push' && github.ref == 'refs/heads/main'"]),
                            ("conclusion", [f"--verify {workflow}", TRUSTED, 'git show "$TRUSTED:.github/ci_select.py"', 'git show "$TRUSTED:.github/ci-inputs.json"', "NEEDS: ${{ toJSON(needs) }}", "PLANNED: ${{ needs.changes.outputs.planned }}"])):
            problems += [f"{workflow}: the job {job} lacks `{w}`" for w in wanted if w not in text.get(job, "")]
        needs = jobs["conclusion"].get("needs") or []
        problems += [f"{workflow}: the conclusion does not wait for {j}" for j in mine if j not in needs]
        problems += [f"{workflow}: `keep` names {j}, which has no parts" for ids in data.get("keep", {}).get(workflow, {}).values() for j in ids if j not in mine]
    slots = json.load(open(runner_slots.TABLE, encoding="utf-8"))["jobs"]
    for workflow in s.FILES:
        want = {n: (j["job"], j.get("only")) for n, j in slots[workflow].items() if j.get("only") != "nightly" and n != "pre-commit"}
        have = {n: (j["job"], j.get("only")) for n, j in data["parts"][workflow].items()}
        problems += [f"{workflow}: '{n}' is {have.get(n)} in ci-inputs.json and {want.get(n)} in runner-slots.json" for n in {*want, *have} if want.get(n) != have.get(n)]
        module = "dart" if workflow == DART else "flutter"
        for part, own in data["parts"][workflow].items():
            problems += [f"{workflow}: {part}: nothing is in the area '{a}'" for a in own["reads"] if not any(fnmatch.fnmatchcase(x, a) for x in areas)]
    return problems


def inputs_rule(inputs, path):
    return next((i for i, (pattern, _) in enumerate(inputs.rules) if pattern.fullmatch(path)), None)


def proof_problems():
    """A small repository with a main, pull requests and runs, and who is believed."""
    problems = []
    for name in [n for n in os.environ if n.startswith("GIT_")]:
        del os.environ[name]  # a hook has them, and they name this repository
    with tempfile.TemporaryDirectory() as root:
        now = 1_800_000_000

        def git(*args, at=now - 5000, text=None):
            env = {**os.environ, "GIT_AUTHOR_DATE": f"{at} +0000", "GIT_COMMITTER_DATE": f"{at} +0000", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}
            return subprocess.run(["git", "-C", root, *args], check=True, capture_output=True, text=True, env=env, input=text).stdout.strip()

        def commit(changes, at):
            for path, text in changes.items():
                os.makedirs(os.path.dirname(os.path.join(root, path)), exist_ok=True)
                with open(os.path.join(root, path), "w", encoding="utf-8") as out:
                    out.write(text)
            git("add", "-A")
            git("commit", "-q", "-m", "x", at=at)
            return git("rev-parse", "HEAD")

        workflow = "name: x\njobs:\n  changes:\n    steps: []\n  a:\n    steps: []\n  b:\n    steps: []\n  conclusion:\n    steps: []\n"
        data = {
            "rules": [["a/**", "a"], ["b/**", "b"], [".github/**", "ci"]],
            "always": {DART: []},
            "name_only": [],
            "parts": {DART: {"a": {"job": "a", "reads": ["a"]}, "b": {"job": "b", "reads": ["b"]}}},
        }
        git("init", "-q", "-b", "main")
        first = commit({"a/x": "1", "b/x": "1", f".github/workflows/{DART}": workflow}, now - 9000)
        second = commit({"b/x": "2"}, now - 8000)
        git("checkout", "-q", "-b", "pr", first)
        request = commit({"a/x": "2"}, now - 7000)
        git("checkout", "-q", "main")
        last = commit({"a/x": "2"}, now - 3000)  # what merging `request` gives
        git("update-ref", "refs/remotes/origin/main", last)
        merged = git("merge-tree", "--write-tree", second, request)

        def run(**changes):
            base = {"id": 1, "path": f".github/workflows/{DART}", "event": "push", "head_branch": "main", "head_sha": last, "created_at": now - 2000, "head_repository": {"full_name": "o/r"}, "jobs": {"a": "success", "b": "success"}, "done": now - 1000, "tree": None}
            return {**base, **changes}

        def stamp(at):
            return datetime.datetime.fromtimestamp(at, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

        queued = {"event": "merge_group", "head_branch": "gh-readonly-queue/main/pr-1-" + "0" * 40}
        pull = {"event": "pull_request", "head_branch": "pr", "head_sha": request, "created_at": now - 6000, "done": now - 5500, "tree": merged}

        def fake(*runs, log=""):
            """The answers of GitHub about these runs."""

            def listed(r):
                jobs = [{"id": r["id"] * 100 + i, "name": n, "conclusion": c, "run_attempt": r.get("attempts", {}).get(n, 1), "completed_at": stamp(r["done"]), "html_url": f"https://github.com/o/r/actions/runs/{r['id']}/job/{r['id'] * 100 + i}"} for i, (n, c) in enumerate(r["jobs"].items())]
                jobs.append({"id": r["id"] * 100 + 99, "name": "changes", "conclusion": "success", "completed_at": stamp(r["done"]), "html_url": "", "steps": [{"name": f"tested-tree {r['tree']}", "conclusion": "success"}]})
                return jobs

            def api(path, raw=False):
                if path.startswith("workflows/"):
                    event = re.search(r"event=(\w+)", path)
                    return {"workflow_runs": [{**r, "created_at": stamp(r["created_at"]), "html_url": f"https://github.com/o/r/actions/runs/{r['id']}"} for r in runs if not event or r["event"] == event[1]]}
                if path.startswith("jobs/"):
                    return log
                r = next(r for r in runs if path.split("/")[1] == str(r["id"]))
                if path == f"runs/{r['id']}":
                    return {**r, "created_at": stamp(r["created_at"]), "repository": {"full_name": "o/r"}, "html_url": f"https://github.com/o/r/actions/runs/{r['id']}"}
                return {"jobs": listed(r)}

            return api

        def find(*runs, tree=None):
            api = fake(*runs)
            repo = s.Git(root)
            found = s.Proofs(repo, s.Inputs(repo, data), api, "o/r", DART, now).find(tree or git("rev-parse", f"{last}^{{tree}}"), ["a", "b"], 99)
            return "".join(sorted(found))

        earlier = run(head_sha=second, created_at=now - 7500, done=now - 7000)
        cases = [
            ("a push to main proves", "ab", find(run())),
            ("the nightly proves", "ab", find(run(event="schedule"))),
            ("an older commit proves what did not change", "b", find(earlier)),
            ("a pull request of this repository proves nothing", "", find(run(**pull))),
            ("nor one from a branch called main on a commit of main", "", find(run(event="pull_request"))),
            # A stacked pull request into a writer's branch runs that branch's workflow, which can pass anything and name
            # the tree of main and its head: no proof either.
            ("a stacked pull request that names the tree of main and its head", "", find(run(**{**pull, "head_branch": "x"}))),
            ("two runs together", "ab", find(run(jobs={"a": "success", "b": "failure"}), {**earlier, "id": 2})),
            ("a failed job is no proof", "b", find(run(jobs={"a": "failure", "b": "success"}))),
            ("a skipped job is no proof", "a", find(run(jobs={"a": "success", "b": "skipped"}))),
            ("a cancelled or missing job is no proof", "", find(run(jobs={"a": "cancelled"}))),
            ("a job that has not ended is no proof", "", find(run(jobs={"a": None, "b": None}))),
            ("a dispatch is no proof", "", find(run(event="workflow_dispatch"))),
            # A merge group runs only the jobs started by the owners of its changed files (ci_gate.py): it proves nothing.
            ("a merge group that reached main proves nothing", "", find(run(**queued))),
            ("a merge group that never reached main proves nothing", "", find(run(**{**queued, "head_sha": request}))),
            ("nor one of another branch's queue", "", find(run(**{**queued, "head_branch": "gh-readonly-queue/x/pr-1-0"}))),
            ("nor a merge group that calls its branch main", "", find(run(**{**queued, "head_branch": "main"}))),
            ("a push to another branch is no proof", "", find(run(head_branch="optlab/L1/x"))),
            ("a branch that calls itself main, with a commit that main does not have", "", find(run(head_sha=request))),
            ("a fork's pull request is no proof", "", find(run(**pull, head_repository={"full_name": "x/r"}))),
            ("nor one whose repository is gone", "", find(run(**pull, head_repository=None))),
            ("a pull request that names another tree is no proof", "", find(run(**{**pull, "tree": "0" * 40}))),
            ("another workflow is no proof", "", find(run(path=".github/workflows/x.yaml"))),
            ("nor one whose path only begins with this one's", "", find(run(path=f".github/workflows/{DART}.old"))),
            ("a job that passed only on a re-run is no proof", "b", find(run(attempts={"a": 2}))),
            ("an old run is no proof", "", find(run(created_at=now - 8 * 86400))),
            ("a job that ended after this moment is no proof", "", find(run(done=now + 10))),
            ("a run is not its own proof", "", find(run(id=99))),
            ("a tree with another workflow file has no proof", "", find(run(), tree=changed(git, root, DART, workflow))),
        ]
        problems += [f"{what}: wanted '{want}', got '{got}'" for what, want, got in cases if want != got]

        # Which jobs are left out, and whether the conclusion believes it.
        repo = s.Git(root)
        three = {**data, "parts": {DART: {**data["parts"][DART], "c": {"job": "b", "reads": ["b"]}}}}

        def select(*runs, manifest=data, kind="push"):
            return s.select(repo, s.Inputs(repo, manifest), fake(*runs), "o/r", DART, kind, 99, now)

        skip, proofs, _ = select(run())
        kept = {**data, "keep": {DART: {"push": ["b"]}}}
        cases = [
            ("every part of both jobs proven", ["a", "b"], skip),
            ("a job with a part that is not proven runs", ["a"], select(run(), manifest=three)[0]),
            ("with all its parts proven it does not", ["a", "b"], select(run(jobs={"a": "success", "b": "success", "c": "success"}), manifest=three)[0]),
            ("a job that `keep` names runs on that kind of run", ["a"], select(run(), manifest=kept)[0]),
            ("but not on another", ["a", "b"], select(run(), manifest=kept, kind="pull_request")[0]),
        ]

        def verify(skip, proofs, needs, *runs):
            os.environ["GITHUB_EVENT_NAME"] = "push"
            got = s.verify(DART, root, data, skip, proofs, needs, fake(*runs), "o/r", now)
            return [p.split(":")[0] for p in got]

        skipped = {"a": {"result": "skipped"}, "b": {"result": "skipped"}}
        other = run(id=2, head_sha=second, created_at=now - 7500, done=now - 7000)
        cases += [
            ("proofs that hold", [], verify(skip, proofs, skipped, run())),
            ("a job that ran after all", [], verify(skip, proofs, {**skipped, "a": {"result": "success"}}, run())),
            ("a job left out that failed", ["a"], verify(skip, proofs, {**skipped, "a": {"result": "failure"}}, run())),
            ("a part without a proof", ["a"], verify(skip, {"b": proofs["b"]}, skipped, run())),
            ("a proof in another repository", ["a"], verify(skip, {**proofs, "a": proofs["a"].replace("o/r", "o/x")}, skipped, run())),
            ("a proof that names another job", ["a"], verify(skip, {**proofs, "a": proofs["b"]}, skipped, run())),
            ("a proof whose job failed", ["a"], verify(skip, proofs, skipped, run(jobs={"a": "failure", "b": "success"}))),
            ("a proof whose job passed only on a re-run", ["a"], verify(skip, proofs, skipped, run(attempts={"a": 2}))),
            ("a proof from a pull request", ["a", "b"], verify(skip, proofs, skipped, run(**pull))),
            ("a pull request that names another tree", ["a", "b"], verify(skip, proofs, skipped, run(**{**pull, "tree": "0" * 40}))),
            ("a proof from a fork", ["a", "b"], verify(skip, proofs, skipped, run(**pull, head_repository={"full_name": "x/r"}))),
            ("a proof with other inputs", ["a"], verify(skip, {**proofs, "a": proofs["a"].replace("runs/1/job/100", "runs/2/job/200")}, skipped, run(), other)),
            ("a proof that is too old", ["a", "b"], verify(skip, proofs, skipped, run(created_at=now - 8 * 86400))),
            ("a proof that was young enough when the plan was made", [], verify(skip, proofs, skipped, run(created_at=now - 6.9 * 86400, done=now - 6.9 * 86400 + 600))),
            ("the conclusion judges the age at the time of the plan", [], [] if s.planned(str(now - 3600), now) == now - 3600 else ["wrong"]),
            ("but never at a time after its own", [], [] if s.planned(str(now + 3600), now) == now and s.planned("", now) is None else ["wrong"]),
            ("a job that this run cannot leave out", ["zzz"], verify(["zzz"], proofs, {"zzz": {"result": "skipped"}}, run())),
        ]

        # The nightly fails a job that a push since the nightly before left out.
        nightly = run(id=5, event="schedule", created_at=now - 500, done=now - 100, jobs={"a": "failure", "b": "success"})
        before = run(id=4, event="schedule", created_at=now - 9500, done=now - 9400)
        lines, found = s.holes(5, root, data, fake(nightly, before, run(), log="x\nci-select: left out [\"a\", \"b\"]\n"))
        cases += [
            ("a hole", ["a"], [f.split(":")[0][2:] for f in found]),
            ("with the same inputs", True, all("SAME INPUTS" in f for f in found)),
            ("no hole when nothing was left out", [], s.holes(5, root, data, fake(nightly, before, run(), log="ci-select: left out []"))[1]),
            ("no hole from a push before the nightly before", [], s.holes(5, root, data, fake(nightly, before, run(created_at=now - 9600), log="ci-select: left out [\"a\"]"))[1]),
            ("no hole from a merge group that reached main", [], [f.split(":")[0][2:] for f in s.holes(5, root, data, fake(nightly, before, run(**queued), log="ci-select: left out [\"a\"]"))[1]]),
            ("none from a merge group that did not", [], s.holes(5, root, data, fake(nightly, before, run(**{**queued, "head_sha": request}), log="ci-select: left out [\"a\"]"))[1]),
        ]
        problems += [f"{what}: wanted {want}, got {got}" for what, want, got in cases if want != got]
        if git("rev-parse", "main") != last:
            problems.append("the test changed its main")
    return problems


def changed(git, root, workflow, text):
    """The tree of the checkout with a new head of the workflow file; the index is put back."""
    path = os.path.join(root, ".github", "workflows", workflow)
    with open(path, "w", encoding="utf-8") as out:
        out.write("env: {X: 1}\n" + text)
    git("add", "-A")
    tree = git("write-tree")
    git("reset", "-q", "--hard")
    return tree


def download_problems():
    """A clone without blobs, as in the CI jobs `changes` and `conclusion`: what is missing comes in one download, which is tried
    again; without an answer the check fails, in git's own words. $FAKE_DOWN: what the next downloads do instead."""
    says = "fatal: unable to access 'origin': no answer"
    fake = f"""#!/bin/sh
case " $* " in *" fetch "*)
  todo=$(head -n 1 "$FAKE_DOWN"); tail -n +2 "$FAKE_DOWN" > "$FAKE_DOWN.next"; mv "$FAKE_DOWN.next" "$FAKE_DOWN"
  case "$todo" in
    fails) echo "{says}" >&2; exit 128 ;;
    hangs) (sleep 4; : > "$FAKE_DOWN.late"); exit 1 ;;
    brings-nothing) mv "$FAKE_ORIGIN" "$FAKE_ORIGIN.gone"; exit 0 ;;
  esac ;;
esac
exec {shutil.which("git")} "$@"
"""
    was, problems = dict(os.environ), []
    with tempfile.TemporaryDirectory() as top:
        origin, down, trace, config = (os.path.join(top, name) for name in ("origin", "down", "trace", "config"))
        with open(config, "w", encoding="utf-8") as out:
            out.write("[maintenance]\n\tauto = false\n")  # it would run on while this folder is deleted
        os.environ.update(GIT_CONFIG_GLOBAL=config, GIT_CONFIG_SYSTEM=os.devnull, FAKE_DOWN=down, FAKE_ORIGIN=origin, GIT_TRACE=trace, PATH=f"{top}/bin:{was['PATH']}")
        os.mkdir(os.path.join(top, "bin"))
        with open(os.path.join(top, "bin", "git"), "w", encoding="utf-8") as out:
            out.write(fake)
        os.chmod(out.name, 0o755)

        def git(folder, *args):
            return subprocess.run(["git", "-C", folder, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args], check=True, capture_output=True, text=True).stdout.strip()

        os.mkdir(origin)
        git(origin, "init", "-q", "-b", "main")
        for setting in ("uploadpack.allowFilter", "uploadpack.allowAnySHA1InWant"):
            git(origin, "config", setting, "true")
        os.makedirs(os.path.join(origin, ".github/workflows"))
        for name, text in {f"workflows/{DART}": "name: x\njobs:\n  a:\n    steps: [one.sh, two.sh]\n", "one.sh": "1", "two.sh": "2"}.items():
            with open(os.path.join(origin, ".github", name), "w", encoding="utf-8") as out:
                out.write(text)
        git(origin, "add", "-A")
        git(origin, "commit", "-q", "-m", "x")
        data = {"rules": [], "always": {DART: []}, "name_only": [], "parts": {DART: {"a": {"job": "a", "reads": []}}}}

        def fingerprint(*downloads):
            """(whether there is one, the error, how many downloads git really did, the log) in a new clone."""
            clone = tempfile.mkdtemp(dir=top)
            git(top, "clone", "-q", "--no-checkout", "--filter=blob:none", f"file://{origin}", clone)
            with open(down, "w", encoding="utf-8") as out:
                out.writelines(f"{download}\n" for download in downloads)
            open(trace, "w", encoding="utf-8").close()
            repo = s.Git(clone)
            repo.PAUSES, repo.LIMIT = (0,) * len(repo.PAUSES), 1 if "hangs" in downloads else repo.LIMIT
            with contextlib.redirect_stderr(io.StringIO()) as log:
                try:
                    got, error = bool(s.Inputs(repo, data).fingerprint("HEAD", DART, "a")), ""
                except s.GitError as caught:
                    got, error = False, str(caught)
            with open(trace, encoding="utf-8") as lines:
                return got, error, sum("built-in: git fetch" in line for line in lines), log.getvalue()

        for what, downloads, want, words, tries in (
            ("all that is missing in one download", (), (True, 1), "", 0),
            ("two downloads without an answer", ("fails", "fails"), (True, 1), "", 2),
            ("three of them", ("fails", "fails", "fails"), (False, 0), says, 2),
            ("one without an end", ("hangs",), (True, 1), "", 1),
            ("three of them", ("hangs", "hangs", "hangs"), (False, 0), "no end within 1 s", 2),
        ):
            got, error, count, log = fingerprint(*downloads)
            if (got, count) != want or not error.startswith(words) or bool(error) != bool(words) or log.count("; trying again in 0 s") != tries:
                problems.append(f"download: {what}: wanted {want}, {words!r} and {tries} more tries, got {got, count}, {error!r} and {log!r}")
            if "hangs" in downloads and (os.path.exists(f"{down}.late") or "no end within 1 s" not in log):
                problems.append(f"download: {what}: the helper of git ran on, or the log does not say why: {log!r}")
        got, error, _, _ = fingerprint("brings-nothing")
        if got or not error.startswith("fatal: ") or "origin" not in error:
            problems.append(f"download: one that ends well and brings nothing, and then no network: wanted git's error, got {got} and {error!r}")
    os.environ.clear()
    os.environ.update(was)
    return problems


def reads_problems():
    """ci_select_reads.py on a small repository: scripts, e2e.yaml, and the labels it cannot resolve."""
    import ci_select_reads as r

    files = {
        "m/MODULE.bazel": 'module(name = "m")\n',
        "m/BUILD.bazel": 'filegroup(name = "top", srcs = ["top.txt"])\n',
        "m/top.txt": "",
        "m/a/BUILD.bazel": 'filegroup(name = "a", srcs = ["a.txt"])\n',
        "m/a/a.txt": "",
        "m/b/BUILD.bazel": 'filegroup(name = "b", srcs = ["b.txt"])\n',
        "m/b/b.txt": "",
        "m/c/BUILD.bazel": 'filegroup(name = "c", srcs = ["c.txt"])\n',
        "m/c/c.txt": "",
        "m/e2e/w/MODULE.bazel": 'bazel_dep(name = "m", version = "0")\nlocal_path_override(module_name = "m", path = "../..")\n',
        "m/e2e/w/BUILD.bazel": "",
        "m/e2e/w/e2e.yaml": "commands:\n  - bazel build @m//c:c\n",
        "m/e2e/w/query.sh": "#!/bin/sh\nbazel query 'kind(alias, @m//...)'\n./more.sh\n",
        "m/e2e/w/more.sh": "#!/bin/sh\nbazel build //:x @m//b:b\n",
        "m/e2e/v/MODULE.bazel": 'bazel_dep(name = "m", version = "0")\nlocal_path_override(module_name = "m", path = "../..")\n',
        "m/e2e/v/BUILD.bazel": "",
        "m/e2e/v/run.sh": "#!/bin/sh\n./next.sh\n",
        "m/e2e/v/next.sh": "#!/bin/sh\nbazel build @m//a:a\n",
    }
    graph = r.Graph(list(files), lambda p: files.get(p, ""))

    def read(run, folder="m/e2e/w"):
        nodes, _ = r.starts(graph, {"steps": [{"working-directory": folder, "run": run}]}, {}, "m")
        return {p for p in graph.closure(nodes) if p.endswith(".txt")}

    def unresolved(text, name="m/x/BUILD.bazel"):
        tree = {"m/MODULE.bazel": 'module(name = "m")\n', "m/a/b/BUILD.bazel": "", name: text}
        return [t for _, _, t in r.Graph(list(tree), tree.get).unresolved()]

    def bzl_reads(text):
        tree = dict(files, **{"m/a/d/BUILD.bazel": 'filegroup(name = "d", srcs = ["d.txt"])\n', "m/a/d/d.txt": "", "m/e2e/v/defs.bzl": text, "m/e2e/v/BUILD.bazel": 'load(":defs.bzl", "x")\nx(name = "y")\n'})
        nodes, _ = r.starts(r.Graph(list(tree), lambda p: tree.get(p, "")), {"steps": [{"working-directory": "m/e2e/v", "run": "bazel build //:y"}]}, {}, "m")
        return {p for p in r.Graph(list(tree), lambda p: tree.get(p, "")).closure(nodes) if p.endswith(".txt")}

    class Inputs:
        def __init__(self, declared):
            self.declared = declared

        def area(self, path):
            return path.split("/")[1] if path.count("/") > 1 else "*"

        def reads(self, workflow, part):
            return self.declared

    hand = {"m/e2e/w/query.sh": {"label": {"reads": ["zz"], "why": "planted"}}}
    jobs = {"w.yaml": {"jobs": {"j": {"runs-on": "x", "steps": [{"working-directory": "m/e2e/w", "run": "./query.sh"}]}}}}
    found = [("m/x.bzl", 3, "//a/"), ("m/x.bzl", 4, "//b/")]

    def made(text):
        text = 'NAMES = ["a", "b"]\n' + text
        tree = ast.parse(text)
        return graph.made(tree.body[-1], tree, "m/x")

    cases = [
        ("a script that a step runs, which queries the whole module", {"m/top.txt", "m/a/a.txt", "m/b/b.txt", "m/c/c.txt"}, read("./query.sh")),
        ("a script that the step's script runs", {"m/a/a.txt"}, read("./run.sh", "m/e2e/v")),
        ("the commands of the workspace's e2e.yaml", {"m/c/c.txt"}, read("true")),
        ("a package that `+` puts together", ["//a/"], unresolved('filegroup(name = "x", srcs = ["//a/" + "b:b"])\n')),
        ("a package of a module that `+` finishes", ["@m//a/"], unresolved('filegroup(name = "x", srcs = ["@m//a/" + "b"])\n')),
        ("a package that .format() fills in", ["@m//{}:c"], unresolved('filegroup(name = "x", srcs = ["@m//{}:c".format("a")])\n')),
        ("a package that `%` fills in", ["//a/%s:c"], unresolved('filegroup(name = "x", srcs = ["//a/%s:c" % "b"])\n')),
        ("a package that an f-string fills in", ["//{}:c"], unresolved('x = f"//{y}:c"\n')),
        ("but not a name that code finishes", [], unresolved('filegroup(name = "x", srcs = ["//a:" + "b", "//a:%s" % "a"])\n')),
        ("nor a label written out from its parts, nor another repository", [], unresolved('x = "//%s:%s" % (a, b)\ny = "@platforms//os:%s" % c\nz = "@{}__{}//:x".format(a, b)\n')),
        ("the names a comprehension makes", ["a_test", "b_test"], made('[sh_test(name = n + "_test") for n in NAMES]\n')),
        ("the names a comprehension makes from pairs, with a filter", ["x_a"], made('[t(name = "{}_{}".format(k, v[:1])) for k, v in {"x": "ab", "y": "cd"}.items() if k != "y"]\n')),
        ("but no call it does not know", None, made('[t(name = n) for n in glob(["*.sh"])]\n')),
        ("and no code of the tree", None, made('[t(name = n) for n in __import__("os").listdir(".")]\n')),
        ("nor an attribute that is not a str method", None, made('[t(name = n.__class__) for n in NAMES]\n')),
        ("a prefix kept in a name, which `+` finishes", ["@m//a/"], unresolved('_P = "@m//a/"\nx = _P + "b:b"\n', "m/x/defs.bzl")),
        ("a package that is no package but starts some", ["//a"], unresolved('_P = "//a"\n')),
        ("a join with a piece of a label", ["'/'.join(['@m//a', 'b:b'])", "@m//a"], unresolved('x = "/".join(["@m//a", "b:b"])\n', "m/x/defs.bzl")),
        ("but not a label of test data that starts no package, nor lines of text", [], unresolved('x = ["//base", "//q"]\ny = "\\n".join(["// a comment", "z"])\n', "m/x/defs.bzl")),
        ("a .bzl label whose name code fills in reads its package", {"m/a/a.txt"}, bzl_reads('def x(name):\n    native.filegroup(name = name, srcs = ["@m//a:%s" % "a"])\n')),
        ("a .bzl label whose package code finishes reads every package below its start", {"m/a/a.txt", "m/a/d/d.txt"}, bzl_reads('def x(name):\n    native.filegroup(name = name, srcs = ["@m//a/{}:a".format("d")])\n')),
        ("a .bzl prefix that `+` finishes reads every package below it", {"m/a/a.txt", "m/a/d/d.txt"}, bzl_reads('def x(name):\n    native.filegroup(name = name, srcs = ["@m//a/" + "x:y"])\n')),
        ("a module that a .bazelrc of the workspace takes from this repository", "m", r.Graph(["m/MODULE.bazel", "m/e2e/s/MODULE.bazel", "m/e2e/s/.bazelrc.checkout"], {"m/MODULE.bazel": 'module(name = "m")\n', "m/e2e/s/MODULE.bazel": 'bazel_dep(name = "m", version = "1")\n', "m/e2e/s/.bazelrc.checkout": "common --override_module=m=../..\n"}.get).repos("m/e2e/s").get("m")),
        ("a part that reaches a file of `by_hand` reads what the entry says", [("w.yaml", "j", "zz")], [x[:3] for x in r.lacking(graph, Inputs(["e2e"]), jobs, {"w.yaml": {"j": {}}}, {"w.yaml": "m"}, hand) if x[2] == "zz"]),
        ("unless the part declares it", [], [x for x in r.lacking(graph, Inputs(["zz"]), jobs, {"w.yaml": {"j": {}}}, {"w.yaml": "m"}, hand) if x[2] == "zz"]),
        ("`by_hand` lists each label, not its file", 1, len(r.hand_problems(found, {"m/x.bzl": {"//a/": {"reads": [], "why": "x"}}}))),
        ("`by_hand` lists no label that is gone, and says what each reads", 2, len(r.hand_problems(found[:1], {"m/x.bzl": {"//a/": {"why": "x"}, "//c/": {"reads": [], "why": "x"}}}))),
    ]
    return [f"reads: {what}: wanted {wanted}, got {got}" for what, wanted, got in cases if got != wanted]


def main():
    problems = manifest_problems() + planted_changes() + proof_problems() + download_problems() + reads_problems()
    print("\n".join(problems) if problems else f"ok: {len(BREAKING)} breaking and {len(HARMLESS)} harmless changes")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
