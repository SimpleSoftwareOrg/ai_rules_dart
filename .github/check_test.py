"""Tests of check.py that need no Bazel. Run: python3 -I .github/check_test.py"""
import contextlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
import check as c  # noqa: E402

PREK = """\
\u00d7 rules_dart
  check yaml..............................(no files to check)Skipped
  trim trailing whitespace................Failed
  - hook id: trailing-whitespace
  - exit code: 1
  - files were modified by this hook

    Fixing docs/git.txt
  typos...................................Failed
  - hook id: typos
  - exit code: 2

    error: `recieve` should be `receive`
  prettier................................Passed
\u00d7 <workspace>
  actionlint workflows....................Failed
  - hook id: actionlint
  - exit code: 1

    checking 3 files
    .github/workflows/a.yaml:3:1: unexpected key

    2 lines more
  runner slots............................Failed
  - hook id: runner-slots
  - exit code: 1
"""


def configured(label, size=""):
    return {"id": {"targetConfigured": {"label": label}}, "configured": {"testSize": size} if size else {}}


def summary(label, status):
    return {"id": {"testSummary": {"label": label}}, "testSummary": {"overallStatus": status}}


def action(kind, label, **files):
    return {"id": {"actionCompleted": {"label": label}}, "action": {"type": kind, **{k: {"uri": v} for k, v in files.items()}}}


# The jobs of the merge queue that have no part in check.py, each with the reason. A new job goes here or into JOBS there.
NOT_HERE = {
    "dart-ci.yaml": {
        "test-windows": "another system", "format-hermeticity": "builds under every strategy", "quick-a": "fetches that must fail", "quick-b": "strict builds",
        "quick-c": "builds that must fail", "quick-e": "builds everything twice", "quick-f": "runs tests with coverage", "ops-tests": "tests of the runner's image",
        "e2e-floor": "end-to-end", "test-windows-main": "another system", "test-windows-launch": "another system", "test-windows-cache": "another system",
        "test-windows-runner": "another system",
        "snippet-tests": "builds the README's workspace", "examples": "builds the examples",
    },
    "flutter-ci.yaml": {
        "e2e-linux-app": "end-to-end", "e2e-linux-small": "end-to-end", "e2e-linux-android": "end-to-end", "e2e-linux-examples": "end-to-end",
        "e2e-init": "end-to-end", "e2e-windows": "another system", "snippet-tests": "builds the README's workspace", "examples": "builds the examples",
    },
}
# Jobs that run in the queue without the gate, so check does not list them.
BESIDES = {"changes": "asks the gate", "fail-fast": "stops the others", "conclusion": "reads the others", "pre-commit": "the hooks, which check runs",
           "ban-list-lint": "the ban-list lint without the job `test`, which check runs"}


def rule(name, kind, *inputs):
    return json.dumps({"type": "RULE", "rule": {"name": name, "ruleClass": kind, "ruleInput": list(inputs)}})


def change(*paths, same=()):
    """A Check of a change of these files; `same` holds the Dart files of them that are not new"""
    check = c.Check("HEAD", "")
    check.paths, check.same = [*paths, *same], set(same)
    return check


def steps():
    return {step for jobs in c.JOBS.values() for parts, _ in jobs.values() for step in parts}


def due(check):
    return {step for step in steps() if check.due(step)}


class CheckTest(unittest.TestCase):
    def test_every_job_that_the_workflows_start_in_the_queue_is_listed_and_has_a_part_here_or_a_reason(self):
        for workflow in c.JOBS:
            with open(os.path.join(c.ROOT, ".github/workflows", workflow), encoding="utf-8") as text:
                jobs = re.findall(r"^  ([\w-]+):\n(.*?)(?=^  [\w-]+:\n|\Z)", text.read().partition("\njobs:\n")[2], re.DOTALL | re.MULTILINE)
            when = {name: " ".join(re.findall(r"^    if: (.*)", body, re.MULTILINE)) for name, body in jobs}
            queued = {name for name, condition in when.items() if "event_name == " not in condition or "event_name == 'merge_group'" in condition}
            self.assertGreater(len(queued), 10)
            self.assertEqual(queued - set(BESIDES), {*c.JOBS[workflow], *NOT_HERE[workflow]}, workflow)
            # A change that starts everything.
            self.assertEqual(queued - set(BESIDES), set(change("rules_dart/MODULE.bazel").queue(workflow, ["rules_dart/MODULE.bazel"])), workflow)

    def test_the_gate_says_which_steps_run(self):
        dart = {"every target of rules_dart", "every branch of every select in rules_dart", "every target of rules_dart/tools", "docs of rules_dart",
                "runnable targets of rules_dart"}
        flutter = {"every target of rules_flutter", "docs of rules_flutter", "runnable targets of rules_flutter"}
        tests = {step for step in steps() if step.startswith(("ban-list", "format"))}
        for paths, module in {
            ("rules_flutter/MODULE.bazel",): flutter,
            ("rules_flutter/MODULE.bazel.lock",): flutter,
            ("rules_dart/.bazelrc",): dart | flutter,
            ("rules_dart/dart/internal/utils.bzl",): dart | flutter,
            ("rules_flutter/flutter/defs.bzl",): flutter,
            ("rules_flutter/tools/doc_check/allowlist.txt",): {"docs of rules_flutter", "every target of rules_flutter"},
            (".github/workflows/dart-ci.yaml",): set(),
        }.items():
            self.assertEqual(due(change(*paths)) - tests, module, paths)
        # The text of a Dart file changes nothing that Bazel loads; a new one does.
        self.assertEqual(due(change(same=["rules_dart/dart/private/tools/copy_tree.dart"])), set())
        self.assertLessEqual(dart, due(change("rules_dart/dart/private/tools/copy_tree.dart")))
        # So does one that a module extension reads.
        self.assertEqual(c.only_run(["rules_dart/dart/private/tools/copy_tree.dart", "rules_dart/dart/pub/private/pub_scan.dart", "rules_dart/dart/defs.bzl"]),
                         {"rules_dart/dart/private/tools/copy_tree.dart"})

    def test_the_queue_runs_the_lint_of_every_dart_file_that_is_linted_here(self):
        folders = {}
        for path in c.tool_tests.git_paths("ls-files", "*.dart"):
            if c.workspace_of(path):
                folders.setdefault(os.path.dirname(path), path)
        self.assertGreater(len(folders), 100)
        check = change()
        for path in folders.values():
            step = f" and small tests in {c.workspace_of(path)}"
            workflow, job = next((w, j) for w, jobs in c.JOBS.items() for j, (parts, _) in jobs.items() if any(p.endswith(step) for p in parts))
            self.assertIn(job, check.queue(workflow, [path]), path)

    def test_the_runner_budget_reads_only_what_starts_it(self):
        with open(os.path.join(c.ROOT, ".github/runner-budget.sh"), encoding="utf-8") as text:
            files = re.findall(r'"\$(?:here|root)/([^"$]+)', text.read())
        self.assertGreater(len(files), 2)
        for file in files:
            self.assertTrue(file.startswith(".github/") or os.path.exists(os.path.join(c.ROOT, ".github", file)), file)

    def run_without_bazel(self, check, *steps, answer=""):
        """What the steps print; every command succeeds, and a query has this answer."""
        with tempfile.TemporaryDirectory() as scratch:
            with open(os.path.join(scratch, "bazel"), "w", encoding="utf-8") as fake:
                fake.write("#!/bin/sh\n")
            os.chmod(os.path.join(scratch, "bazel"), 0o755)
            check.logs, out = scratch, io.StringIO()
            with (mock.patch.dict(os.environ, PATH=f"{scratch}:{os.environ['PATH']}"), contextlib.redirect_stdout(out),
                  mock.patch.object(c.tool_tests, "query", lambda *_: answer.splitlines())):
                for step in steps:
                    step(check)
            return out.getvalue()

    def test_a_step_has_the_name_that_the_table_of_the_jobs_gives_it(self):
        check = change("rules_dart/dart/extensions.bzl", "rules_dart/tools/inventory/lib/lint.dart", "rules_dart/dart/private/tools/copy_tree.dart",
                       "rules_flutter/flutter/private/goldens/comparator.dart")
        answer = "\n".join(rule("//x:t", "dart_test", label) for label in (
            "//inventory:lib/lint.dart", "//dart/private/tools:copy_tree.dart", "//flutter/private/goldens:comparator.dart"))
        with mock.patch.object(c.tool_tests, "graph_of", lambda workspace: c.tool_tests.Graph([], [])):
            self.run_without_bazel(check, c.ban_list, c.targets, answer=answer)
        self.assertEqual(steps() - set(check.ran), set())

    def test_what_follows_a_workspace_that_does_not_load_waits(self):
        check = change("rules_dart/dart/extensions.bzl")
        with mock.patch.object(c, "analysis", lambda _, workspace: workspace != "rules_dart"):
            self.run_without_bazel(check, c.targets)
        self.assertEqual(check.ran, {})
        self.assertRegex(check.left[0], "^the other steps of rules_dart, ")

    def test_the_end_names_the_jobs_of_the_queue_and_never_says_that_all_is_well(self):
        check = change("rules_flutter/MODULE.bazel")
        self.run_without_bazel(check, lambda check: c.analysis(check, "rules_flutter"))
        lines, some, none = c.queue_lines(check)
        self.assertEqual((some, none), (1, 10))
        self.assertIn("a part ran here: quick (not `bazel mod tidy`", lines[0])
        # A step of the job that did not run is named too.
        check = change("rules_dart/dart/extensions.bzl")
        check.ran = {"ban-list lint": True, "docs of rules_dart": False}
        self.assertIn(" test (not every target of rules_dart/tools, format and small tests in rules_dart/tools, format, lint and small tests in rules_dart, "
                      "the unit tests of the rules (`cd rules_dart && bazel test //dart/tests/...`), the end-to-end tests)", c.queue_lines(check)[0][0])
        check = change("rules_flutter/MODULE.bazel")
        self.run_without_bazel(check, lambda check: c.analysis(check, "rules_flutter"))
        self.assertIn("unit-tests", lines[1])
        with mock.patch.dict(c.JOBS["flutter-ci.yaml"], clear=True):  # as for a job that nobody told check.py about
            self.assertIn("not run here: e2e-init, ", c.queue_lines(check)[0][0])

    def test_a_deleted_file_that_a_target_names_is_a_fault_and_a_dart_file_belongs_to_the_targets_of_all_packages(self):
        check = change("rules_flutter/tools/gone.dart", "rules_flutter/tools/also_gone.dart", "rules_flutter/tools/doc_check/api_docs_test.dart",
                       "rules_flutter/tools/doc_check/failure.dart", "rules_flutter/tools/doc_check/markdown.dart")
        answer = "\n".join([
            rule("//docs:api_docs_test", "dart_test", "//tools/doc_check:api_docs_test.dart"), rule("//docs:genrule", "genrule", "//tools/doc_check:api_docs_test.dart"),
            rule("//docs:files", "filegroup", "//tools/doc_check:api_docs_test.dart"), rule("//docs:other", "dart_library", "//docs:files"),
            rule("//tools/doc_check:lib", "dart_library", "//tools/doc_check:markdown.dart"), rule("//docs:readme_test", "dart_test", "//tools/doc_check:lib"),
            json.dumps({"type": "SOURCE_FILE", "sourceFile": {"name": "//tools/doc_check:markdown.dart"}}),
            rule("//flutter/tests:x_test", "dart_test", c.label("rules_flutter", "tools/gone.dart")),
        ])
        found = set()
        out = self.run_without_bazel(check, lambda check: found.update(c.linted(check, "rules_flutter")), answer=answer)
        self.assertEqual(found, {"//docs:api_docs_test", "//docs:other", "//tools/doc_check:lib", "//docs:readme_test"})
        self.assertEqual(re.findall("^FAULT .*", out, re.MULTILINE), [
            "FAULT rules_flutter/tools/gone.dart is gone, but still named by //flutter/tests:x_test in rules_flutter. Cure: take it out of the BUILD file, or bring it back"])
        self.assertEqual(check.left, ["format and lint of rules_flutter/tools/doc_check/failure.dart: no Dart target of rules_flutter names it"])

    def test_the_first_error_of_bazel_stands_for_those_that_follow_from_it(self):
        self.assertIsNone(c.first_error(["INFO: x", "ERROR: Build did NOT complete successfully", 'ERROR: Evaluation of query "deps(//...)" failed']))
        self.assertEqual(c.first_error("""\
WARNING: x
ERROR: Traceback (most recent call last):
\tFile "/x/flutter/defs.bzl", line 62, column 6, in <toplevel>
\t\tload("@rules_dart//dart/internal:utils.bzl", "has_link_hooks")
Error: file '@rules_dart//dart/internal:utils.bzl' does not contain symbol 'has_link_hooks'
ERROR: error loading package 'a': initialization of module 'flutter/defs.bzl' failed
ERROR: error loading package 'b': initialization of module 'flutter/defs.bzl' failed
ERROR: command succeeded, but not all targets were analyzed""".splitlines()), (
            "Error: file '@rules_dart//dart/internal:utils.bzl' does not contain symbol 'has_link_hooks'",
            ['File "/x/flutter/defs.bzl", line 62, column 6, in <toplevel>', 'load("@rules_dart//dart/internal:utils.bzl", "has_link_hooks")'], 2))
        self.assertEqual(c.first_error(["ERROR: module a@9 not found in registries:", " * https://b", "INFO: y"]), ("module a@9 not found in registries:", ["* https://b"], 0))

    def test_the_cure_of_a_missing_tool_and_of_a_lost_download(self):
        for line, cure in {
            "runner-budget: yq is missing": "install yq",
            "python3 is missing": "install python3",
            "large_blobs.sh: line 3: git: command not found": "install git",
            "ERROR: Error downloading [https://x/y.zip] to /z: Read timed out": "a download failed on the network: run `./check` again",
            "ERROR: Error downloading [https://x/y.zip] to /z: GET returned 404 Not Found": c.REPAIR,
            "ERROR: x is out of date": c.REPAIR,
            "x is out of date": "the usual one",
        }.items():
            check, out = change(), io.StringIO()
            with contextlib.redirect_stdout(out):
                check.broken("a step", [line], 1, "the usual one")
            self.assertIn(f"Cure: {cure}\n", out.getvalue())

    def test_the_same_error_in_two_steps_is_one_fault(self):
        check, out = change(), io.StringIO()
        with contextlib.redirect_stdout(out):
            for step in ("commit messages", "ban-list lint"):
                check.broken(step, ["ERROR: x.bzl:1:2: name 'y' is not defined"], 1, "`git commit --amend`")
        self.assertEqual(out.getvalue().splitlines(), [
            "FAULT commit messages: x.bzl:1:2: name 'y' is not defined. Cure: repair the file that it names", "      | ban-list lint: the same error as above"])
        self.assertEqual((check.faults, check.ran), (1, {"commit messages": False, "ban-list lint": False}))

    def test_lint_is_claimed_only_where_the_analyzer_runs(self):
        for workspace in c.WORKSPACES:
            with open(os.path.join(c.ROOT, workspace, ".bazelrc"), encoding="utf-8") as text:
                self.assertEqual("--output_groups=+dart_analyze" in text.read(), workspace != c.UNLINTED, workspace)
        check = change("rules_dart/tools/inventory/lib/lint.dart")
        self.run_without_bazel(check, lambda check: c.linted(check, c.UNLINTED))
        self.assertIn("lint does not run for rules_dart/tools, in CI either: 1 changed Dart files", check.left)

    def test_a_git_that_dies_ends_the_check(self):
        with tempfile.TemporaryDirectory() as scratch:
            with open(os.path.join(scratch, "git"), "w", encoding="utf-8") as fake:
                fake.write("#!/bin/sh\nkill -9 $$\n")
            os.chmod(os.path.join(scratch, "git"), 0o755)
            with mock.patch.dict(os.environ, PATH=f"{scratch}:{os.environ['PATH']}"):
                for ask in (lambda: c.git("status", "--porcelain"), lambda: c.git("merge-base", "a", "HEAD", fine=(0, 1, 128)), lambda: c.only_run(["a.dart"])):
                    self.assertRaisesRegex(SystemExit, "ended with -9, so this check is not complete", ask)

    def test_windows_is_told_in_one_sentence(self):
        with mock.patch.object(sys, "platform", "win32"), self.assertRaisesRegex(SystemExit, "^check: it does not run on Windows: [^\\n]*$"):
            c.main()

    def test_a_failed_hook_has_its_name_and_the_line_that_matters(self):
        self.assertEqual(c.failed_hooks(PREK.splitlines()), [
            ("trim trailing whitespace", "trailing-whitespace", True, "Fixing docs/git.txt"),
            ("typos", "typos", False, "error: `recieve` should be `receive`"),
            ("actionlint workflows", "actionlint", False, ".github/workflows/a.yaml:3:1: unexpected key"),
            ("runner slots", "runner-slots", False, ""),
        ])

    def test_the_events_give_lint_format_and_failed_tests_and_name_what_did_not_run(self):
        logs = {
            "lint": "Analyzing\n\x1b[1minfo - x/a.dart:3:7 - No type. - a_type\x1b[0m\ninfo - x/a.dart:5:1 - Old. - b - baselined (1/1)\nerror - x/a.dart:9:1 - Bad. - c\n",
            "format": "Changed x/a.dart\nFormatted 1 file (1 changed)\n",
            "odd": "\nno such file\n",
        }
        events = [
            configured("//x:lib"), configured("//x:small_test", "SMALL"), configured("//x:slow_test", "MEDIUM"), configured("//x:flaky_test", "SMALL"),
            action("DartAnalyze", "//x:lib", stderr="lint"), action("DartAnalyze", "//x:small_test", stderr="lint"),
            action("DartFormat", "//x:lib", stdout="format"), action("DartKernel", "//x:lib", stdout="odd"),
            {"id": {"actionCompleted": {"label": "//x:good"}}, "action": {"type": "DartFormat", "success": True}},
            summary("//x:small_test", "FAILED"), summary("//x:flaky_test", "FLAKY"),
        ]
        faults, larger = c.faults_of(events, "rules_dart", lambda uri: logs.get(uri, ""))
        self.assertEqual([what for what, _ in faults], [
            "lint: info - x/a.dart:3:7 - No type. - a_type",
            "lint: error - x/a.dart:9:1 - Bad. - c",
            "format: rules_dart/x/a.dart",
            "DartKernel of rules_dart//x:lib: no such file",
            "rules_dart//x:small_test failed",
        ])
        self.assertIn('-- format "$PWD/x/a.dart"', faults[2][1])
        self.assertEqual(larger, ["//x:slow_test"])

    def test_a_file_belongs_to_the_innermost_workspace_that_is_linted(self):
        for path, workspace in {
            "rules_dart/tools/inventory/lib/a.dart": "rules_dart/tools",
            "rules_dart/dart/private/tools/a.dart": "rules_dart",
            "rules_flutter/tools/doctor/a.dart": "rules_flutter",
            "rules_flutter/e2e/hello_world/a.dart": "",
            "rules_dart/dev/a.dart": "",
            "rules_dart/tools/conformance/overlays/large/a.dart": "",
            "docs/a.py": "",
        }.items():
            self.assertEqual(c.workspace_of(path), workspace, path)

    def test_a_label_is_in_the_package_of_the_file(self):
        self.assertEqual(c.label("rules_dart/tools", "inventory/lib/rules/depset.dart"), "//inventory:lib/rules/depset.dart")

    def test_one_server_at_a_time_and_no_pager(self):
        with tempfile.TemporaryDirectory() as scratch:
            with open(os.path.join(scratch, "bazel"), "w", encoding="utf-8") as fake:
                fake.write(f'#!/bin/sh\necho "$(basename "$PWD") $* $PAGER" >> {scratch}/calls\n')
            os.chmod(os.path.join(scratch, "bazel"), 0o755)
            check = c.Check("HEAD", scratch)
            with mock.patch.dict(os.environ, PATH=f"{scratch}:{os.environ['PATH']}", PAGER="less"), contextlib.redirect_stdout(io.StringIO()):
                for where in ("rules_dart", "rules_dart", "rules_flutter"):
                    check.run("a", ["bazel", "test"], where)
            with open(os.path.join(scratch, "calls"), encoding="utf-8") as calls:
                self.assertEqual(calls.read().splitlines(), ["rules_dart test cat", "rules_dart test cat", "rules_dart shutdown less", "rules_flutter test cat"])

    def test_the_script_at_the_root_starts_it(self):
        told = subprocess.run([os.path.join(c.ROOT, "check"), "--help"], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True).stderr
        self.assertIn(c.__doc__.strip(), told)

    def test_what_check_calls_is_there(self):
        with open(c.__file__, encoding="utf-8") as text:
            script = text.read()
        files = set(re.findall(r'"((?:\.github|docs)/[\w./-]+\.(?:sh|py))"', script))
        self.assertGreater(len(files), 4)
        self.assertEqual([n for n in re.findall(r"\btool_tests\.(?!py\b)(\w+)", script) if not hasattr(c.tool_tests, n)], [])
        for file in [*files, "rules_dart/e2e/run_home/run_home_test.sh", "rules_flutter/e2e/run_home/run_home_test.sh"]:
            self.assertTrue(os.access(os.path.join(c.ROOT, file), os.R_OK), file)
        for module in ("rules_dart", "rules_flutter"):
            with open(os.path.join(c.ROOT, module, "e2e/run_home/run_home_test.sh"), encoding="utf-8") as text:
                self.assertIn("== --registry", text.read())


if __name__ == "__main__":
    unittest.main()
