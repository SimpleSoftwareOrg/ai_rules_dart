"""Tests of tool_tests.py that need no Bazel. Run: python3 -I .github/tool_tests_test.py"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tool_tests as t  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(t.__file__)))
# A commit in a linked worktree runs its hooks with GIT_DIR and GIT_INDEX_FILE set: without this the commits that a test
# makes in its own folder land on the branch that is being committed to.
for name in [n for n in os.environ if n.startswith("GIT_")]:
    del os.environ[name]


def summary(label, status):
    return {"id": {"testSummary": {"label": label}}, "testSummary": {"overallStatus": status}}


def output(label, shard=1):
    files = [{"name": n, "uri": f"file:///logs/{label[2:].replace(':', '/')}/{shard}/{n}"} for n in ("test.log", "test.xml")]
    return {"id": {"testResult": {"label": label, "run": 1, "shard": shard, "attempt": 1}}, "testResult": {"testActionOutput": files}}


def skipped(label):
    return {"id": {"targetCompleted": {"label": label}}, "aborted": {"reason": "SKIPPED"}}


def cases(failed, passed):
    return "<testsuites><testsuite>" + '<testcase name="a"><failure/></testcase>' * failed + '<testcase name="b"/>' * passed + "</testsuite></testsuites>"


def rule(name, kind, inputs=(), tags=()):
    attribute = [{"name": "tags", "stringListValue": list(tags)}]
    return json.dumps({"type": "RULE", "rule": {"name": name, "ruleClass": kind, "ruleInput": list(inputs), "attribute": attribute}})


def source(name, loads=()):
    return json.dumps({"type": "SOURCE_FILE", "sourceFile": {"name": name, "subinclude": list(loads)}})


# A tool folder whose files only the package next door names, as the Java tools of the Android model.
LINES = [
    rule("//tools/next:args_test", "java_test", ["//tools/next:ArgsTest.java", "//tools/java:sub/Args.java"]),
    rule("//tools/next:made_test", "dart_test", ["//tools/java:made.dart"]),
    rule("//tools/next:folder_test", "sh_test", ["//tools/java:shapes"]),
    rule("//tools/next:by_hand_test", "sh_test", ["//tools/java:sub/Args.java"], ["manual"]),
    rule("//elsewhere:rules_test", "sh_test", ["//tools/java:sub/Args.java"]),
    rule("//tools/java:make", "genrule", ["//tools/java:template.txt"]),
    json.dumps({"type": "GENERATED_FILE", "generatedFile": {"name": "//tools/java:made.dart", "generatingRule": "//tools/java:make"}}),
    *map(source, ("//tools/next:ArgsTest.java", "//tools/java:sub/Args.java", "//tools/java:template.txt", "//tools/java:shapes", "//tools/java:unread.txt")),
    source("//tools/java:BUILD.bazel", ["//tools/java:own.bzl"]),
    source("//tools/next:BUILD.bazel", ["//tools/rules:shared.bzl", "@other//tools/rules:far.bzl"]),
    json.dumps({"type": "PACKAGE_GROUP", "packageGroup": {"name": "//tools:friends"}}),
]
FILES = {"tools/java/BUILD.bazel", "tools/java/sub/Args.java", "tools/java/template.txt", "tools/java/shapes/a/b.txt", "tools/java/unread.txt",
         "tools/java/own.bzl", "tools/next/BUILD.bazel", "tools/next/ArgsTest.java", "tools/rules/shared.bzl", "tools/rules/BUILD.bazel",
         "tools/rules/far.bzl", "tools/java/overlay/BUILD.bazel"}


class ToolTests(unittest.TestCase):
    def test_only_files_below_the_tool_folders_count(self):
        paths = ["rules_dart/dart/private/tools/a/b.dart", "rules_dart/tools/perf/c.dart", "rules_dart/dart/private/x.bzl",
                 "rules_dart/tools/perf/README.md", "rules_flutter/tools/d.dart", "docs/tools/e.py"]
        self.assertEqual(t.of_module("rules_dart", paths), {"rules_dart": ["dart/private/tools/a/b.dart"], "rules_dart/tools": ["perf/c.dart"]})
        self.assertEqual(t.of_module("rules_flutter", paths), {"rules_flutter": ["tools/d.dart"]})
        self.assertEqual(t.of_module("rules_flutter", paths[:4]), {})

    def test_a_change_of_the_job_runs_all_tests_of_a_workspace(self):
        for path in t.SELF:
            self.assertTrue(os.path.exists(os.path.join(ROOT, path)), path)
            self.assertEqual(t.of_module("rules_flutter", ["rules_flutter/tools/a.dart", path]), {"rules_flutter": None})
        changed = t.of_module("rules_dart", [path, "rules_dart/dart/private/tools/a.dart"])
        self.assertEqual(changed, {"rules_dart/tools": None, "rules_dart": ["dart/private/tools/a.dart"]})

    def test_every_tool_folder_exists(self):
        for workspaces in t.WORKSPACES.values():
            for workspace, patterns in workspaces.items():
                self.assertTrue(os.path.exists(os.path.join(ROOT, workspace, "MODULE.bazel")))
                for pattern in patterns:
                    self.assertTrue(os.path.isdir(os.path.join(ROOT, workspace, pattern[2:-3])), pattern)

    def reach(self, file):
        graph = t.Graph(LINES, ["//tools/..."])
        return {test.partition(":")[2] for test in graph.reach(file, FILES.__contains__, {"tools/java/overlay"})}

    def test_a_file_counts_whoever_names_it(self):
        self.assertEqual(self.reach("tools/java/sub/Args.java"), {"args_test"})  # not the manual one, nor the one of the rules
        self.assertEqual(self.reach("tools/java/template.txt"), {"made_test"})
        self.assertEqual(self.reach("tools/java/shapes/a/b.txt"), {"folder_test"})
        self.assertEqual(self.reach("tools/next/ArgsTest.java"), {"args_test"})
        self.assertEqual(self.reach("tools/java/unread.txt"), set())
        self.assertEqual(self.reach("tools/java/not_in_a_target.txt"), {"args_test", "made_test", "folder_test"})  # deleted

    def test_a_build_file_stands_for_its_package_and_a_bzl_file_for_those_that_load_it(self):
        self.assertEqual(self.reach("tools/java/BUILD.bazel"), {"args_test", "made_test", "folder_test"})
        self.assertEqual(self.reach("tools/java/own.bzl"), {"args_test", "made_test", "folder_test"})
        self.assertEqual(self.reach("tools/rules/shared.bzl"), {"args_test", "made_test", "folder_test"})
        self.assertEqual(self.reach("tools/rules/far.bzl"), set())

    def test_a_folder_of_bazelignore_is_no_package(self):
        for file in ("tools/java/overlay/BUILD.bazel", "tools/java/overlay/deleted.dart", "tools/java/overlay/new/BUILD.bazel"):
            self.assertEqual(self.reach(file), set(), file)
        ignored = t.ignored_in(os.path.join(ROOT, "rules_dart", "tools"))
        self.assertEqual(ignored, {"conformance/overlays"})
        self.assertEqual(t.ignored_in(os.path.join(ROOT, ".github")), set())

    def test_a_changed_file_may_have_any_name(self):
        names = ["tools/caf\u00e9 one.dart", 'tools/a "b".dart', "tools/plain.dart"] if os.name != "nt" else ["tools/caf\u00e9 one.dart"]
        with tempfile.TemporaryDirectory() as repo:
            def git(*command):
                subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@localhost", *command], cwd=repo, check=True, capture_output=True)

            git("init", "-q")
            git("commit", "-q", "--allow-empty", "--no-verify", "-m", "base")
            os.mkdir(os.path.join(repo, "tools"))
            for name in names:
                with open(os.path.join(repo, name), "w", encoding="utf-8"):
                    pass
            git("add", "-A")
            git("commit", "-q", "--no-verify", "-m", "names")
            before = os.getcwd()
            os.chdir(repo)
            try:
                self.assertEqual(sorted(t.changed("HEAD^")), sorted(names))
            finally:
                os.chdir(before)

    def test_a_missing_result_is_a_failure_unless_the_test_does_not_fit_the_system(self):
        events = [summary("//a:good", "PASSED"), summary("//a:bad", "FAILED"), summary("//a:shaky", "FLAKY"), skipped("//a:other_system")]
        outcome, left_out = t.results(events, ["//a:good", "//a:bad", "//a:shaky", "//a:other_system", "//a:not_built"], lambda uri: "")
        self.assertEqual({k: v.passed for k, v in outcome.items()}, {"//a:good": True, "//a:bad": False, "//a:shaky": True, "//a:not_built": False})
        self.assertEqual(left_out, ["//a:other_system"])
        for listed in ({}, {"//a:not_built": t.Known(1, 1, "why it fails here")}):
            self.assertIn("was not built", t.judge(1, outcome, listed)["//a:not_built"])

    def test_the_failed_cases_are_counted(self):
        texts = {"/a/dart/1/test.xml": cases(1, 9), "/a/dart/2/test.xml": cases(2, 3), "/a/java/1/test.xml": cases(1, 0),
                 "/a/java/1/test.log": "FAIL: one\nwhy\nFAIL: two\n2 failure(s)\n", "/a/stopped/1/test.xml": "<broken"}
        tests = ["//a:dart", "//a:java", "//a:stopped"]
        events = [output("//a:dart", 1), output("//a:dart", 2), output("//a:java"), output("//a:stopped"), *(summary(x, "FAILED") for x in tests)]
        outcome, _ = t.results(events, tests, lambda uri: texts.get(uri.removeprefix("file:///logs"), ""))
        self.assertEqual({k: (v.failed, v.cases) for k, v in outcome.items()}, {"//a:dart": (3, 15), "//a:java": (2, 2), "//a:stopped": (1, 1)})

    def test_a_known_failure_is_no_error_until_it_passes_or_fails_in_another_way(self):
        listed = {test: t.Known(3, 10, "why it fails here") for test in ("//a:old", "//a:cured")}
        old = {"//a:old": t.Result(False, 3, 10)}
        self.assertEqual(t.judge(3, old, listed), {})
        self.assertEqual(t.judge(3, {"//a:old": t.Result(False, 3, 12)}, listed), {})  # new cases that pass
        for worse in (t.Result(False, 4, 10), t.Result(False, 2, 10), t.Result(False, 3, 9)):
            self.assertIn("cases failed, and the list says 3 of 10", t.judge(3, {"//a:old": worse}, listed)["//a:old"])
        stopped = t.judge(3, {"//a:old": t.Result(False, 1, 1)}, listed)["//a:old"]  # one error for the whole file
        self.assertIn("did not load or ran out of time", stopped)
        self.assertNotIn("1/1", stopped)
        errors = t.judge(3, {**old, "//a:new": t.Result(False, 1, 1), "//a:big": t.Result(False, 2, 9), "//a:cured": t.Result(True, 0, 0)}, listed)
        self.assertEqual(errors, {"//a:new": "failed", "//a:big": "failed (2 of 9 cases)", "//a:cured": "passes now: take it off .github/tool_tests_known_failures.tsv"})

    def test_an_error_of_bazel_counts_when_every_test_passed(self):
        good = {"//a:a": t.Result(True, 0, 0)}
        self.assertEqual(t.judge(0, good, {}), {})
        self.assertEqual(list(t.judge(1, good, {})), [""])
        self.assertEqual(t.judge(4, {}, {}), {})
        self.assertEqual(list(t.judge(4, good, {})), [""])

    def test_a_stopped_author_reads_what_why_and_how(self):
        text = "\n".join(t.advice("windows", "rules_flutter", {"//a:t": "failed"}, {"//a:t": t.reason(["a/t.dart", "a/u.dart"])}))
        for part in ("rules_flutter on Windows", "`//a:t` failed. It ran because this pull request changes `a/t.dart` and 1 more",
                     "cd rules_flutter\nbazel test --test_output=errors //a:t\n", "`Tool tests nightly` on main", "#1793"):
            self.assertIn(part, text)

    def test_the_list_needs_a_count_and_a_cause(self):
        good = "# text\nwindows\tm//a:t\t2/7\tthe cause in words\n"
        self.assertEqual(t.known(good, "windows"), {"m//a:t": t.Known(2, 7, "the cause in words")})
        self.assertEqual(t.known(good, "macos"), {})
        for bad in ("windows\tm//a:t\n", "windows\tm//a:t\t1/1\t\n", "windows\tm//a:t\t1/1\tbroken\n", "windows\tm//a:t\tthe cause in words\n",
                    "windows\tm//a:t\t0/3\tthe cause in words\n", "beos\tm//a:t\t1/1\tthe cause in words\n", good + good):
            with self.assertRaises(ValueError):
                t.known(bad, "windows")

    def test_the_list_of_the_repository(self):
        with open(t.KNOWN, encoding="utf-8") as text:
            content = text.read()
        for system in t.SYSTEMS.values():
            for test in t.known(content, system):
                workspace, target = test.split("//")
                folder, name = target.split(":")
                with open(os.path.join(ROOT, workspace, folder, "BUILD.bazel"), encoding="utf-8") as build:
                    self.assertIn(f'"{name}"', build.read(), f"{test} is not in its BUILD file")


if __name__ == "__main__":
    unittest.main()
