"""Tests flake_sweep_check.py on build events written here. Offline, under a second."""

import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import flake_sweep_check  # noqa: E402


class Check(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.events = []

    def tearDown(self):
        self.dir.cleanup()

    def summary(self, label, status="PASSED", shards=1):
        self.events.append({"id": {"testSummary": {"label": label}},
                            "testSummary": {"overallStatus": status, "shardCount": shards}})

    def result(self, label, status="PASSED", took=1.0, run=1, shard=1, log=None):
        outputs = []
        if log is not None:
            path = os.path.join(self.dir.name, "%s-%d.log" % (label.replace("/", "_").replace(":", "_"), run))
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(log)
            outputs = [{"name": "test.log", "uri": "file://" + path}]
        self.events.append({"id": {"testResult": {"label": label, "run": run, "shard": shard, "attempt": 1}},
                            "testResult": {"status": status, "testAttemptDuration": "%ss" % took,
                                           "testActionOutput": outputs}})

    def timeout(self, label, seconds):
        self.events.append({"id": {"targetCompleted": {"label": label}}, "completed": {"testTimeout": "%ss" % seconds}})

    def check(self, *flags):
        path = os.path.join(self.dir.name, "events.json")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("\n".join(json.dumps(e) for e in self.events) + "\n")
        out = io.StringIO()
        with redirect_stdout(out):
            code = flake_sweep_check.main([*flags, "--report", os.path.join(self.dir.name, "report"), path])
        report = os.path.join(self.dir.name, "report", "problems.json")
        if not os.path.exists(report):
            return code, out.getvalue(), None
        with open(report, encoding="utf-8") as handle:
            return code, out.getvalue(), json.load(handle)

    def test_green(self):
        self.summary("//a:t")
        self.timeout("//a:t", 60)
        self.result("//a:t", took=2, log="ok")
        self.assertEqual(self.check("--timing")[0], 0)
        self.assertIsNone(self.check("--timing")[2])

    def test_nothing_ran(self):
        self.assertEqual(self.check()[0], 1)

    def test_no_build_events(self):
        out = io.StringIO()
        with redirect_stdout(out):
            self.assertEqual(flake_sweep_check.main([os.path.join(self.dir.name, "none.json")]), 1)
        self.assertIn("no build events at", out.getvalue())

    def test_missing_bep_file_beside_green_file_fails_and_reports(self):
        self.summary("//a:ok")
        good = os.path.join(self.dir.name, "dart.json")
        with open(good, "w", encoding="utf-8") as handle:
            handle.write("\n".join(json.dumps(e) for e in self.events) + "\n")
        missing = os.path.join(self.dir.name, "kept_state.json")
        report_dir = os.path.join(self.dir.name, "report")
        out = io.StringIO()
        with redirect_stdout(out):
            code = flake_sweep_check.main(["--report", report_dir, good, missing])
        self.assertEqual(code, 1)
        with open(os.path.join(report_dir, "problems.json"), encoding="utf-8") as handle:
            problems = json.load(handle)
        self.assertEqual(problems, [{
            "label": "//flake_sweep:kept_state.json",
            "rules": ["no build events: kept_state.json is missing"],
            "run": "the build events",
            "log": "(no build events written to kept_state.json)",
        }])

    def test_empty_bep_file_beside_flaky_file_reports_both(self):
        self.summary("//a:flaky", "FLAKY")
        bad = os.path.join(self.dir.name, "dart.json")
        with open(bad, "w", encoding="utf-8") as handle:
            handle.write("\n".join(json.dumps(e) for e in self.events) + "\n")
        empty = os.path.join(self.dir.name, "other.json")
        with open(empty, "w", encoding="utf-8") as handle:
            handle.write("   \n")
        report_dir = os.path.join(self.dir.name, "report")
        out = io.StringIO()
        with redirect_stdout(out):
            code = flake_sweep_check.main(["--report", report_dir, bad, empty])
        self.assertEqual(code, 1)
        with open(os.path.join(report_dir, "problems.json"), encoding="utf-8") as handle:
            problems = json.load(handle)
        self.assertEqual({p["label"]: p["rules"] for p in problems}, {
            "//flake_sweep:other.json": ["no build events: other.json is empty"],
            "//a:flaky": ["FLAKY"],
        })

    def test_flaky_with_the_log_of_the_run_that_failed(self):
        self.summary("//a:t", "FLAKY")
        self.timeout("//a:t", 60)
        self.result("//a:t", took=9, run=1, log="\x1b[31mslow pass\x1b[0m")
        self.result("//a:t", "FAILED", took=1, run=2, log="line\n" * 500 + "Expected: 1\n")
        code, out, problems = self.check("--timing")
        self.assertEqual(code, 1)
        self.assertIn("ERROR: //a:t: FLAKY", out)
        self.assertEqual(len(problems), 1)
        self.assertEqual(problems[0]["label"], "//a:t")
        self.assertEqual(problems[0]["rules"], ["FLAKY"])
        self.assertEqual(problems[0]["run"], "run 2, shard 1, attempt 1")
        self.assertTrue(problems[0]["log"].endswith("Expected: 1\n"))
        self.assertEqual(problems[0]["log"].count("\n"), flake_sweep_check.LOG_LINES)

    def test_failed_every_run(self):
        self.summary("//a:t", "FAILED")
        self.result("//a:t", "FAILED", log="boom")
        code, out, problems = self.check()
        self.assertEqual(code, 1)
        self.assertEqual(problems[0]["rules"], ["failed: FAILED"])
        self.assertEqual(problems[0]["log"], "boom")

    def test_timing_rules_with_the_log_of_the_slowest_run(self):
        self.summary("//a:slow")
        self.timeout("//a:slow", 60)
        for run, took in enumerate([10, 40, 12], 1):
            self.result("//a:slow", took=took, run=run, log="run %d" % run)
        self.summary("//a:long", shards=1)
        self.timeout("//a:long", 900)
        self.result("//a:long", took=200)
        self.summary("//a:fine")
        self.timeout("//a:fine", 60)
        self.result("//a:fine", took=29)
        code, out, problems = self.check("--timing")
        self.assertEqual(code, 1)
        self.assertEqual([p["label"] for p in problems], ["//a:long", "//a:slow"])
        slow = problems[1]
        self.assertEqual(slow["rules"], ["shard 1: p95 40.0s is over half of its 60s timeout"])
        self.assertEqual(slow["log"], "run 2")
        self.assertEqual(problems[0]["rules"], ["unsharded p95 200.0s is over 120s; give it a shard_count"])
        self.assertIn("no test.log on the runner", problems[0]["log"])

    def aborted(self, label, reason="ANALYSIS_FAILURE", description="", key="configuredLabel"):
        body = {"reason": reason}
        if description:
            body["description"] = description
        ident = {key: {"label": label}}
        if key == "configuredLabel":
            ident[key]["configuration"] = {"id": "cfg"}
        self.events.append({"id": ident, "aborted": body})

    def test_timing_only_when_asked(self):
        self.summary("//a:slow")
        self.timeout("//a:slow", 60)
        self.result("//a:slow", took=50)
        self.assertEqual(self.check()[0], 0)
        self.assertEqual(self.check("--timing")[0], 1)

    def test_analysis_failure_beside_passing_tests(self):
        self.summary("//a:ok")
        self.timeout("//a:ok", 60)
        self.result("//a:ok", took=1)
        self.aborted("//a:bad", key="targetConfigured")
        self.aborted("//a:bad", description="\x1b[31mError in fail:\x1b[0m\n" + "line\n" * 300 + "boom\n")
        self.aborted("//a:bad", description="", key="targetConfigured")
        code, out, problems = self.check("--timing")
        self.assertEqual(code, 1)
        self.assertIn("ERROR: //a:bad: failed: ANALYSIS_FAILURE", out)
        self.assertEqual(len(problems), 1)
        self.assertEqual(problems[0]["label"], "//a:bad")
        self.assertEqual(problems[0]["rules"], ["failed: ANALYSIS_FAILURE"])
        self.assertEqual(problems[0]["run"], "analysis")
        self.assertNotIn("\x1b", problems[0]["log"])
        self.assertTrue(problems[0]["log"].endswith("boom\n"))
        self.assertEqual(problems[0]["log"].count("\n"), flake_sweep_check.LOG_LINES)

    def test_analysis_failure_without_test_summaries_still_reports(self):
        self.aborted("//a:bad", reason="LOADING_FAILURE")
        code, out, problems = self.check()
        self.assertEqual(code, 1)
        self.assertIn("no test summaries", out)
        self.assertIn("ERROR: //a:bad: failed: LOADING_FAILURE", out)
        self.assertEqual(problems, [{
            "label": "//a:bad",
            "rules": ["failed: LOADING_FAILURE"],
            "run": "analysis",
            "log": "(no error description in the build events)",
        }])

    def expected(self, label, **completed):
        """A test as Bazel 9.3.0 writes it: configured with a size, then completed, or aborted without a reason."""
        self.events.append({"id": {"targetConfigured": {"label": label}},
                            "configured": {"targetKind": "dart_test rule", "testSize": "SMALL"}})
        self.events.append({"id": {"targetCompleted": {"label": label}},
                            **({"completed": completed} if completed else {"aborted": {}})})

    def test_names_the_tests_that_were_not_built_beside_other_findings(self):
        self.expected("//a:flaky", success=True)
        self.summary("//a:flaky", status="FLAKY")
        self.expected("//a:broken", failureDetail={"message": "worker spawn failed for DartKernel"})
        self.expected("//a:stopped")
        self.expected("//a:left_out_by_a_tag", success=True)
        code, out, problems = self.check()
        self.assertEqual(code, 1)
        self.assertIn("ERROR: //a:broken: no result: the test was not built", out)
        self.assertEqual({p["label"]: p["rules"] for p in problems}, {
            "//a:flaky": ["FLAKY"],
            "//a:broken": ["no result: the test was not built"],
            "//a:stopped": ["no result: the test was not built"],
        })
        self.assertEqual({p["label"]: p["log"] for p in problems}["//a:broken"], "worker spawn failed for DartKernel")

    def test_names_the_only_test_when_it_was_not_built(self):
        self.expected("//a:broken")
        code, _, problems = self.check()
        self.assertEqual(code, 1)
        self.assertEqual([p["label"] for p in problems], ["//a:broken"])

    def test_a_test_for_another_system_is_skipped(self):
        self.summary("//a:ok")
        self.expected("//a:mac")
        self.events[-1]["aborted"] = {"reason": "SKIPPED", "description": "Target //a:mac build was skipped."}
        self.assertEqual(self.check()[0], 0)

    def test_no_result_is_only_for_tests(self):
        self.summary("//a:ok")
        self.events.append({"id": {"targetCompleted": {"label": "//a:library"}}, "completed": {}})
        self.assertEqual(self.check()[0], 0)


if __name__ == "__main__":
    unittest.main()
