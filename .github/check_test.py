"""Tests of check.py that need no Bazel. Run: python3 -I .github/check_test.py"""
import contextlib
import io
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


class CheckTest(unittest.TestCase):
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
        self.assertEqual([n for n in re.findall(r"\btool_tests\.(\w+)", script) if not hasattr(c.tool_tests, n)], [])
        for file in [*files, "rules_dart/e2e/run_home/run_home_test.sh", "rules_flutter/e2e/run_home/run_home_test.sh"]:
            self.assertTrue(os.access(os.path.join(c.ROOT, file), os.R_OK), file)
        for module in ("rules_dart", "rules_flutter"):
            with open(os.path.join(c.ROOT, module, "e2e/run_home/run_home_test.sh"), encoding="utf-8") as text:
                self.assertIn("== --registry", text.read())


if __name__ == "__main__":
    unittest.main()
