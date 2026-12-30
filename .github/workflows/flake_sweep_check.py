#!/usr/bin/env python3
"""Reads the build events of a flake sweep (dart-ci.yaml `flake-sweep`, dart-full.yaml `flake-sweep-nightly`).

Bazel counts a FLAKY test as passed in its exit code, so this fails (exit 1) on any test that was FLAKY or failed
over the sweep's runs, on any target that failed to load or analyze (e.g. under `--keep_going`), on any test that has no
result because it was not built, and with --timing also
on a test shard whose p95 is over half of its timeout (its `size`, or its `timeout` where it states one) and on an
unsharded test whose p95 is over UNSHARDED_CEILING, which needs a `shard_count`. Build events without a test summary
fail it too (nothing ran).

With --report DIR it writes DIR/problems.json for flake_sweep_issue.sh: per test label the rules it tripped and the
end of the log of one run: a run that did not pass, else the slowest one (for an analysis or loading failure and a test
that was not built, what the build events say of it).

Usage: flake_sweep_check.py [--timing] [--report DIR] <build events JSON>...
"""

import argparse
import json
import math
import os
import re
import sys
from urllib.parse import unquote, urlparse

# The longest an unsharded test may take at p95, in seconds, before it has to be split into shards.
UNSHARDED_CEILING = 120.0
# What of a log goes into an issue: its last lines, at most this many characters.
LOG_LINES = 200
LOG_CHARS = 20000
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


# Build event aborted reasons reported as target failures.
ABORT_REASONS = ("ANALYSIS_FAILURE", "LOADING_FAILURE")


def seconds(duration):
    """A protobuf Duration as JSON ("12.5s"), in seconds."""
    return float(duration.rstrip("s"))


class Sweep:
    """What the build events say about each test."""

    def __init__(self):
        self.status = {}  # label -> overall status of its summary
        self.flaky = set()
        self.analysis_failures = {}  # label -> (reason, description)
        self.tests = set()  # labels that Bazel configured as tests
        self.not_built = {}  # label -> description
        self.skipped = set()  # labels that target_compatible_with rules out
        self.shards = {}
        self.timeouts = {}
        self.runs = {}  # (label, shard) -> [seconds]
        self.results = {}  # label -> [(status, seconds, where, log path)]

    def read(self, path):
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                if line.strip():
                    self.note(json.loads(line))

    def note(self, event):
        ident = event.get("id", {})
        aborted = event.get("aborted")
        if aborted and aborted.get("reason") in ABORT_REASONS:
            label = (
                ident.get("configuredLabel", {}).get("label")
                or ident.get("targetConfigured", {}).get("label")
                or ident.get("targetCompleted", {}).get("label")
            )
            if label:
                reason = aborted["reason"]
                desc = aborted.get("description", "")
                if label not in self.analysis_failures or (desc and not self.analysis_failures[label][1]):
                    self.analysis_failures[label] = (reason, desc)
        if aborted and aborted.get("reason") == "SKIPPED" and "targetCompleted" in ident:
            self.skipped.add(ident["targetCompleted"]["label"])
        if "testSize" in event.get("configured", {}):
            self.tests.add(ident["targetConfigured"]["label"])
        if "testSummary" in ident:
            label = ident["testSummary"]["label"]
            summary = event.get("testSummary", {})
            self.shards[label] = summary.get("shardCount", 1)
            self.status[label] = summary.get("overallStatus", "")
            if self.status[label] == "FLAKY":
                self.flaky.add(label)
        elif "testResult" in ident:
            test = ident["testResult"]
            label = test["label"]
            result = event.get("testResult", {})
            status = result.get("status", "")
            if status == "FLAKY":
                self.flaky.add(label)
            shard = test.get("shard", 1)
            duration = seconds(result.get("testAttemptDuration", "0s"))
            self.runs.setdefault((label, shard), []).append(duration)
            where = "run %s, shard %s, attempt %s" % (test.get("run", 1), shard, test.get("attempt", 1))
            log = next((o.get("uri", "") for o in result.get("testActionOutput", []) if o.get("name") == "test.log"), "")
            self.results.setdefault(label, []).append((status, duration, where, log))
        elif "targetCompleted" in ident and "aspect" not in ident["targetCompleted"]:
            label = ident["targetCompleted"]["label"]
            completed = event.get("completed", {})
            if completed.get("testTimeout"):
                self.timeouts[label] = seconds(completed["testTimeout"])
            # Without --keep_going a target that failed, and those Bazel no longer built, are aborted without a reason.
            if not completed.get("success"):
                self.not_built[label] = completed.get("failureDetail", {}).get("message", "")


def p95(values):
    """The nearest-rank 95th percentile of values."""
    ordered = sorted(values)
    return ordered[max(0, math.ceil(0.95 * len(ordered)) - 1)]


def without_result(sweep):
    """The tests that Bazel was to run and did not build. One that a tag filter left out is built, and one for another system is skipped: they are none of them."""
    left = sweep.tests & set(sweep.not_built)
    return sorted(left - sweep.skipped - set(sweep.status) - set(sweep.analysis_failures))


def problems(sweep, timing):
    """[(label, rule)] in the order they are reported."""
    found = [(label, "failed: %s" % reason) for label, (reason, _) in sorted(sweep.analysis_failures.items())]
    found += [(label, "no result: the test was not built") for label in without_result(sweep)]
    found += [(label, "FLAKY") for label in sorted(sweep.flaky)]
    found += [(label, "failed: %s" % status) for label, status in sorted(sweep.status.items())
              if status not in ("PASSED", "FLAKY", "")]
    if not timing:
        return found
    for (label, shard), values in sorted(sweep.runs.items()):
        late = p95(values)
        timeout = sweep.timeouts.get(label)
        if timeout is None:
            found.append((label, "no test timeout in the build events"))
        elif late > timeout / 2:
            found.append((label, "shard %s: p95 %.1fs is over half of its %.0fs timeout" % (shard, late, timeout)))
        if sweep.shards.get(label, 1) <= 1 and late > UNSHARDED_CEILING:
            found.append((label, "unsharded p95 %.1fs is over %.0fs; give it a shard_count" % (late, UNSHARDED_CEILING)))
    return found


def log_of(sweep, label):
    """(where, the end of the log) of a run of label that did not pass, else of its slowest run."""
    if label in sweep.analysis_failures:
        _, desc = sweep.analysis_failures[label]
        if not desc:
            return "analysis", "(no error description in the build events)"
        text = ANSI.sub("", "".join(desc.splitlines(True)[-LOG_LINES:]))
        return "analysis", text[-LOG_CHARS:]
    if label in without_result(sweep):
        return "the build", sweep.not_built[label] or "(no error description in the build events)"
    results = sweep.results.get(label, [])
    if not results:
        return "", ""
    bad = [r for r in results if r[0] != "PASSED"]
    _, _, where, uri = bad[0] if bad else max(results, key=lambda r: r[1])
    path = unquote(urlparse(uri).path) if uri.startswith("file:") else ""
    if not path or not os.path.isfile(path):
        return where, "(no test.log on the runner: %s)" % (uri or "none in the build events")
    with open(path, encoding="utf-8", errors="replace") as handle:
        text = ANSI.sub("", "".join(handle.readlines()[-LOG_LINES:]))
    return where, text[-LOG_CHARS:]


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--timing", action="store_true")
    parser.add_argument("--report")
    parser.add_argument("events", nargs="+")
    args = parser.parse_args(argv)
    sweep = Sweep()
    missing = []
    for path in args.events:
        name = os.path.basename(path)
        if not os.path.isfile(path):
            print("ERROR: no build events at %s: the sweep ended before it wrote them" % path)
            missing.append((name, "missing"))
            continue
        before = os.path.getsize(path)
        with open(path, encoding="utf-8") as handle:
            has_event = any(line.strip() for line in handle)
        if before == 0 or not has_event:
            print("ERROR: no build events at %s: the file is empty" % path)
            missing.append((name, "empty"))
            continue
        sweep.read(path)
    if not sweep.shards:
        print("ERROR: no test summaries in the build events")
        if not sweep.analysis_failures and not without_result(sweep) and not missing:
            return 1
    missing_problems = [
        ("//flake_sweep:%s" % re.sub(r"[^A-Za-z0-9_/.+=,~@-]", "_", name),
         "no build events: %s is %s" % (name, why),
         "the build events",
         "(no build events written to %s)" % name)
        for name, why in missing
    ]
    found = [(label, rule) for label, rule, _, _ in missing_problems] + problems(sweep, args.timing)
    for label, rule in found:
        print("ERROR: %s: %s" % (label, rule))
    if args.report and found:
        missing_info = {label: (where, log) for label, _, where, log in missing_problems}
        report = []
        for label in dict.fromkeys(label for label, _ in found):
            where, log = missing_info[label] if label in missing_info else log_of(sweep, label)
            report.append({"label": label, "rules": [r for l, r in found if l == label], "run": where, "log": log})
        os.makedirs(args.report, exist_ok=True)
        with open(os.path.join(args.report, "problems.json"), "w", encoding="utf-8") as handle:
            json.dump(report, handle, indent=1)
    if found:
        return 1
    print("OK: %d tests, none FLAKY or failed%s" % (len(sweep.shards), ", every p95 within its size and shard_count" if args.timing else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
