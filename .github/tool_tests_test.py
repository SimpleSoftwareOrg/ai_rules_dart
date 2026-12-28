"""Tests of tool_tests.py that need no Bazel. Run: python3 -I .github/tool_tests_test.py"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tool_tests as t  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(t.__file__)))


def summary(label, status):
    return {"id": {"testSummary": {"label": label}}, "testSummary": {"overallStatus": status}}


def skipped(label):
    return {"id": {"targetCompleted": {"label": label}}, "aborted": {"reason": "SKIPPED"}}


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

    def test_what_stands_for_a_file(self):
        files = {"a/BUILD.bazel", "a/t.dart", "a/s/u.dart", "a/r.bzl"}
        for file, want in {
            "a/t.dart": ("//a:t.dart", True),
            "a/s/u.dart": ("//a:s/u.dart", True),
            "a/r.bzl": ("//a:*", False),
            "a/BUILD.bazel": ("//a:*", False),
            "a/deleted.dart": ("//a:*", False),
            "a/deleted/BUILD.bazel": ("//a:*", False),
        }.items():
            self.assertEqual(t.label(file, files.__contains__), want, file)

    def test_a_missing_result_is_a_failure_unless_the_test_does_not_fit_the_system(self):
        events = [summary("//a:good", "PASSED"), summary("//a:bad", "FAILED"), summary("//a:shaky", "FLAKY"), skipped("//a:other_system")]
        self.assertEqual(
            t.results(events, ["//a:good", "//a:bad", "//a:shaky", "//a:other_system", "//a:not_built"]),
            {"//a:good": True, "//a:bad": False, "//a:shaky": True, "//a:not_built": False},
        )

    def test_a_known_failure_is_no_error_until_it_passes(self):
        causes = {"//a:old": "why it fails here", "//a:cured": "why it failed here"}
        self.assertEqual(t.judge(3, {"//a:old": False}, causes), [])
        errors = t.judge(3, {"//a:old": False, "//a:new": False, "//a:cured": True}, causes)
        self.assertEqual(errors, ["//a:new failed", "//a:cured passes now: take it off tool_tests_known_failures.tsv"])

    def test_an_error_of_bazel_counts_when_every_test_passed(self):
        self.assertEqual(t.judge(0, {"//a:a": True}, {}), [])
        self.assertEqual(len(t.judge(1, {"//a:a": True}, {})), 1)
        self.assertEqual(t.judge(4, {}, {}), [])
        self.assertEqual(len(t.judge(4, {"//a:a": True}, {})), 1)

    def test_the_list_needs_a_cause(self):
        good = "# text\nwindows\tm//a:t\tthe cause in words\n"
        self.assertEqual(t.known(good, "windows"), {"m//a:t": "the cause in words"})
        self.assertEqual(t.known(good, "macos"), {})
        for bad in ("windows\tm//a:t\n", "windows\tm//a:t\t\n", "windows\tm//a:t\tbroken\n", "beos\tm//a:t\tthe cause in words\n", good + good):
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
