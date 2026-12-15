#!/usr/bin/env python3
"""The real-plugin iOS build matrix (POD-2), the macOS half of ios_plugin_matrix.

Reads the plugins ``expected.json`` records as ``ok`` and builds each spoke's
device library for the iOS device platform; ``build_expected.json`` names the
builds that are gated today, each by ``ok``, a compile-error substring, or an
expected failure ``{"error": <substring>, "issue": <number>}`` that names the
open issue it waits on. The device library's default outputs hold the archives of
all the plugin's own native code, Objective-C included (#928): what an app links.
Each build also prints ``REPORT <plugin>: repositories=<n> actions=<n>``: the repositories it
fetched and the actions it ran, or ``unmeasured`` where Bazel's output does not say.
What the Linux side refuses, and where, is asserted by ``e2e.yaml``.

The runner holds no plugin names: it is driven entirely by the JSON data files
beside it, so a later item changes a behaviour by editing one entry and not
this file.
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

ROOT = Path(__file__).resolve().parent
EXPECTED_PATH = ROOT / "expected.json"
# The matrix is two apps (README.md): SwiftPM cannot resolve every plugin in one. Each is a Bazel
# workspace with its own `expected.json`, pubspec, model and hub; the report covers both.
APP_DIRS = (".", "google_sign_in_app")
BUILD_EXPECTED_PATH = ROOT / "build_expected.json"
BAZEL = ("bazel", "--max_idle_secs=60")
BUILD_TARGET = "@deps__{plugin}//:{plugin}_apple_ios"
IOS_ARM64_PLATFORM = "--platforms=@rules_flutter//flutter/platforms:ios_arm64"
IOS_ARM64_CPU = "--ios_multi_cpus=arm64"
IOS_BUILD_FLAGS = (IOS_ARM64_PLATFORM, IOS_ARM64_CPU)
OUTPUT_TAIL_LINES = 30


@dataclass(frozen=True)
class Outcome:
    """One command's exit code and combined standard output and error."""

    returncode: int
    output: str
    # The repositories this build fetched, from its own output base's `external/`; None when the
    # build ran in a shared output base, where a repository fetched earlier is not fetched again.
    fetched: tuple[str, ...] | None = None
    swiftpm_fetched: int | None = None


@dataclass(frozen=True)
class Result:
    """One PASS, FAIL or RECORD line in the report."""

    name: str
    status: str
    detail: str = ""


Runner = Callable[[list[str]], Outcome]


def run_bazel(args: list[str], app_dir: str = ".") -> Outcome:
    """Run one Bazel command in the workspace of one app and return its combined output."""
    try:
        completed = subprocess.run(
            [*BAZEL, *args],
            cwd=ROOT / app_dir,
            capture_output=True,
            text=True,
            check=False,
        )
    except FileNotFoundError as error:
        raise SystemExit(f"run_matrix: cannot run bazel: {error}") from error
    return Outcome(completed.returncode, (completed.stdout or "") + (completed.stderr or ""))


def _force_remove(function: Callable[[str], object], path: str, _error: object) -> None:
    """`shutil.rmtree` handler: Bazel writes read-only files into its output base."""
    os.chmod(path, stat.S_IRWXU)
    function(path)


def run_bazel_cold(args: list[str], app_dir: str = ".") -> Outcome:
    """Run one Bazel command in an output base of its own, so it fetches everything it needs.

    The report's repository and action counts then measure one plugin alone, not what an earlier
    build left behind. The output base is removed afterwards; `--repository_cache` is shared, so
    nothing is downloaded twice.
    """
    base = tempfile.mkdtemp(prefix="matrix_output_base_")
    try:
        command = [BAZEL[0], f"--output_base={base}", *BAZEL[1:], *args]
        try:
            completed = subprocess.run(
                command, cwd=ROOT / app_dir, capture_output=True, text=True, check=False
            )
        except FileNotFoundError as error:
            raise SystemExit(f"run_matrix: cannot run bazel: {error}") from error
        external = Path(base) / "external"
        names = sorted(
            entry.name
            for entry in (external.iterdir() if external.is_dir() else [])
            if entry.is_dir() and not entry.name.startswith("@") and entry.name != "_main"
        )
        subprocess.run(
            [BAZEL[0], f"--output_base={base}", "shutdown"],
            cwd=ROOT / app_dir,
            capture_output=True,
            check=False,
        )
        return Outcome(
            completed.returncode,
            (completed.stdout or "") + (completed.stderr or ""),
            tuple(names),
            sum(1 for name in names if "+swift_" in name),
        )
    finally:
        shutil.rmtree(base, onerror=_force_remove)


def _read_object(path: Path, what: str) -> dict[str, object]:
    """Read a non-empty JSON object with non-empty string keys, naming the file on every failure."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except OSError as error:
        raise SystemExit(f"run_matrix: cannot read {what} {path}: {error}") from error
    except json.JSONDecodeError as error:
        raise SystemExit(f"run_matrix: {what} {path} is not valid JSON: {error}") from error
    if not isinstance(data, dict) or not data:
        raise SystemExit(f"run_matrix: {what} {path} must be a non-empty JSON object")
    for key in data:
        if not isinstance(key, str) or not key:
            raise SystemExit(f"run_matrix: {what} {path} has an empty or non-string key")
    return data


def load_json(path: Path, what: str) -> dict[str, str]:
    """Read a JSON object of string values, naming the file on every failure."""
    data = _read_object(path, what)
    for key, value in data.items():
        if not isinstance(value, str) or not value:
            raise SystemExit(f"run_matrix: {what} {path} entry {key!r} must be a non-empty string")
    return data  # type: ignore[return-value]


def parse_build_expected(data: dict[str, object], where: str) -> tuple[dict[str, str], dict[str, int]]:
    """Split build_expected.json into each plugin's expectation and the issue an expected failure waits on.

    An entry is `"ok"`, a compile-error substring, or `{"error": <substring>, "issue": <number>}`:
    a build that must fail until that issue is fixed. Its report names the issue.
    """
    gated: dict[str, str] = {}
    issues: dict[str, int] = {}
    for key, value in data.items():
        if isinstance(value, str) and value:
            gated[key] = value
            continue
        if isinstance(value, dict) and set(value) == {"error", "issue"}:
            error, issue = value["error"], value["issue"]
            if isinstance(error, str) and error and error != "ok" and type(issue) is int and issue > 0:
                gated[key] = error
                issues[key] = issue
                continue
        raise SystemExit(
            f"run_matrix: {where} entry {key!r} must be \"ok\", a non-empty error substring, or "
            '{"error": "<substring>", "issue": <issue number>}'
        )
    return gated, issues


def load_build_expected(path: Path) -> tuple[dict[str, str], dict[str, int]]:
    """Read build_expected.json: see `parse_build_expected`."""
    return parse_build_expected(_read_object(path, "build_expected.json"), f"build_expected.json {path}")


def compare(expected: str, outcome: Outcome) -> tuple[bool, str]:
    """Whether one outcome satisfies one expectation, with a reason when it does not.

    ``ok`` requires exit 0. Anything else is a refusal substring: the command
    must exit non-zero and print the substring in its combined output.
    """
    if expected == "ok":
        if outcome.returncode == 0:
            return True, ""
        return False, f"expected exit 0, got {outcome.returncode}"
    if not expected:
        return False, "the expected refusal substring is empty"
    if outcome.returncode == 0:
        return False, f"expected a refusal containing {expected!r}, but the command exited 0"
    if expected not in outcome.output:
        return False, f"refusal substring {expected!r} is missing from the output"
    return True, ""


def build_command(plugin: str) -> list[str]:
    """The Bazel arguments that build one plugin's generated iOS device library."""
    return ["build", *IOS_BUILD_FLAGS, BUILD_TARGET.format(plugin=plugin)]


UNMEASURED = "unmeasured"
_FETCH_LINE = re.compile(r"Fetching repository (@@?[^\s;]+)")
_ACTIONS_LINE = re.compile(r"Build completed successfully, (\d+) total actions?")


@dataclass(frozen=True)
class Measurement:
    """What one build cost: repositories fetched and actions run; `None` when it cannot be measured."""

    repositories: int | None
    actions: int | None
    swiftpm_repositories: int | None = None


def measure(outcome: Outcome) -> Measurement:
    """Count the distinct repositories a build fetched and the actions it ran.

    Both come from Bazel's own output and only a build that completed has them: a failed build, or
    output without the summary line, is `unmeasured` rather than a guess of zero.
    """
    summary = _ACTIONS_LINE.search(outcome.output)
    if outcome.returncode != 0 or summary is None:
        return Measurement(None, None)
    if outcome.fetched is not None:
        return Measurement(len(outcome.fetched), int(summary.group(1)), outcome.swiftpm_fetched)
    fetched = {match.group(1) for match in _FETCH_LINE.finditer(outcome.output)}
    return Measurement(len(fetched), int(summary.group(1)))


def format_measurement(measurement: Measurement) -> str:
    """The report text of one measurement; a number that cannot be measured is `unmeasured`."""
    repositories = UNMEASURED if measurement.repositories is None else str(measurement.repositories)
    actions = UNMEASURED if measurement.actions is None else str(measurement.actions)
    text = f"repositories={repositories} actions={actions}"
    if measurement.swiftpm_repositories is not None:
        text += f" swiftpm_repositories={measurement.swiftpm_repositories}"
    return text


def print_build_failure(args: list[str], outcome: Outcome) -> None:
    """Print a failing build's command and the tail of its combined output."""
    print(f"build command: {' '.join([*BAZEL, *args])}")
    lines = outcome.output.splitlines()
    print(f"build output (last {OUTPUT_TAIL_LINES} lines):")
    if not lines:
        print("<no output>")
        return
    for line in lines[-OUTPUT_TAIL_LINES:]:
        print(line)


def run_build(
    expected: dict[str, str],
    gated: dict[str, str],
    runner: Runner,
    check_gated: bool = True,
    issues: dict[str, int] | None = None,
) -> list[Result]:
    """Build every expected-ok plugin for iOS, gating only the entries build_expected.json names.

    `check_gated` also fails a gated plugin that is not expected ok; with several apps the caller
    checks the gated plugins against all of them (`unknown_gated`) and passes False. `issues` names
    the open issue of each expected failure, which its result line repeats.
    """
    issues = issues or {}
    plugins = [name for name, value in expected.items() if value == "ok"]
    results = []
    for plugin in plugins:
        args = build_command(plugin)
        outcome = runner(args)
        print(f"REPORT {plugin}: {format_measurement(measure(outcome))}")
        if outcome.returncode != 0:
            print_build_failure(args, outcome)
        if plugin not in gated:
            actual = "ok" if outcome.returncode == 0 else "fail"
            results.append(Result(plugin, "RECORD", f"build {actual}"))
            continue
        ok, detail = compare(gated[plugin], outcome)
        issue = issues.get(plugin)
        if issue is not None:
            detail = (
                f"fails as expected until #{issue} is fixed"
                if ok
                else f"{detail} (expected failure of #{issue}: if it is fixed, map the plugin to \"ok\")"
            )
        results.append(Result(plugin, "PASS" if ok else "FAIL", detail))
    if check_gated:
        results.extend(unknown_gated(plugins, gated))
    return results


def unknown_gated(ok_plugins: list[str], gated: dict[str, str]) -> list[Result]:
    """A FAIL for each gated build whose plugin no app expects ok."""
    return [
        Result(plugin, "FAIL", "gated build plugin is not an expected-ok plugin")
        for plugin in gated
        if plugin not in ok_plugins
    ]


def report(results: list[Result], mode: str) -> int:
    """Print one line per result, then the summary; return 1 when one failed."""
    for result in results:
        line = f"{result.status} {result.name}"
        if result.detail:
            line += f": {result.detail}"
        print(line)
    failed = sum(1 for result in results if result.status == "FAIL")
    print(f"\n{mode}: {len(results) - failed} passed, {failed} failed, {len(results)} total")
    return 1 if failed else 0


def _run_build_captured(gated: dict[str, str], outcome: Outcome) -> tuple[list[Result], str]:
    """Run one fake build with stdout captured, returning its results and printed text."""
    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        results = run_build({"alpha_plugin": "ok"}, gated, lambda _args: outcome)
    return results, buffer.getvalue()


def _self_test_build_cases() -> tuple[list[str], int]:
    """Exercise build flags, substring gating and failure output with fake outcomes."""
    errors: list[str] = []
    command = build_command("alpha_plugin")
    if IOS_ARM64_PLATFORM not in command:
        errors.append(f"build command lacks {IOS_ARM64_PLATFORM!r}: {command}")
    if IOS_ARM64_CPU not in command:
        errors.append(f"build command lacks {IOS_ARM64_CPU!r}: {command}")

    compile_error = "ios/Classes/Foo.swift:12:9: error: cannot find 'FLTMaxSize' in scope"
    table = [
        ("compile error with the gated substring", "error:", Outcome(1, compile_error), "PASS"),
        ("compile error that exited 0", "error:", Outcome(0, compile_error), "FAIL"),
        (
            "incompatible platform refusal",
            "error:",
            Outcome(1, "ERROR: target is not compatible with target platform @platforms//os:ios"),
            "FAIL",
        ),
        (
            "missing target refusal",
            "error:",
            Outcome(1, "ERROR: no such target '@deps__alpha_plugin//:alpha_plugin_apple_ios'"),
            "FAIL",
        ),
        ("empty gated substring", "", Outcome(1, compile_error), "FAIL"),
        ("gated ok with exit 0", "ok", Outcome(0, ""), "PASS"),
        ("gated ok with a non-zero exit", "ok", Outcome(1, "ERROR: analysis failed"), "FAIL"),
    ]
    for name, want, outcome, expected_status in table:
        results, _ = _run_build_captured({"alpha_plugin": want}, outcome)
        if results[0].status != expected_status:
            errors.append(f"{name}: expected {expected_status}, got {results[0].status} ({results[0].detail})")

    recorded, _ = _run_build_captured({}, Outcome(1, "compile failed"))
    if recorded[0].status != "RECORD" or recorded[0].detail != "build fail":
        errors.append(f"ungated failing build must RECORD build fail: {recorded}")

    tail_source = "\n".join(f"line {number}" for number in range(1, OUTPUT_TAIL_LINES + 6))
    tail_source += f"\n{compile_error}"
    _, printed = _run_build_captured({"alpha_plugin": "error:"}, Outcome(1, tail_source))
    if "build command: " not in printed or "@deps__alpha_plugin//:alpha_plugin_apple_ios" not in printed:
        errors.append(f"failing build did not print its command: {printed!r}")
    if "line 1\n" in printed or compile_error not in printed:
        errors.append(f"failing build did not print the output tail: {printed!r}")
    return errors, len(table) + 1


def _self_test_measure_cases() -> tuple[list[str], int]:
    """Exercise the per-plugin report: repositories fetched and action count, or `unmeasured`."""
    errors: list[str] = []
    built = Outcome(
        0,
        "Fetching repository @@+flutter+swift_nanopb_abc; starting\n"
        "Fetching repository @@+flutter+swift_nanopb_abc; starting\n"
        "Fetching repository @@+flutter+swift_promises_def\n"
        "INFO: Build completed successfully, 17 total actions\n",
    )
    table = [
        ("a build that fetched and ran", built, "repositories=2 actions=17"),
        (
            "a build that fetched nothing",
            Outcome(0, "INFO: Build completed successfully, 1 total action\n"),
            "repositories=0 actions=1",
        ),
        (
            "a build that ran no action",
            Outcome(0, "INFO: Build completed successfully, 0 total actions\n"),
            "repositories=0 actions=0",
        ),
        ("a failed build", Outcome(1, "ERROR: analysis failed"), "repositories=unmeasured actions=unmeasured"),
        (
            "a build with no summary line",
            Outcome(0, "nothing useful"),
            "repositories=unmeasured actions=unmeasured",
        ),
    ]
    for name, outcome, want in table:
        got = format_measurement(measure(outcome))
        if got != want:
            errors.append(f"measure: {name}: expected {want!r}, got {got!r}")
    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        run_build({"alpha_plugin": "ok"}, {}, lambda _args: built)
    cold = Outcome(0, "INFO: Build completed successfully, 291 total actions\n", ("a", "b+swift_c", "d+swift_e"), 2)
    if format_measurement(measure(cold)) != "repositories=3 actions=291 swiftpm_repositories=2":
        errors.append(f"measure: a build with its own output base: {format_measurement(measure(cold))!r}")
    failed_cold = Outcome(1, "ERROR", ("a",), 0)
    if format_measurement(measure(failed_cold)) != "repositories=unmeasured actions=unmeasured":
        errors.append("measure: a failed build in its own output base must be unmeasured")
    if "REPORT alpha_plugin: repositories=2 actions=17" not in buffer.getvalue():
        errors.append(f"run_build did not print the per-plugin report: {buffer.getvalue()!r}")
    return errors, len(table) + 3


def _self_test_apps_cases() -> tuple[list[str], int]:
    """The build covers every app, and a gated plugin only needs to be ok in one of them."""
    errors: list[str] = []
    seen: list[str] = []

    def runner(args: list[str]) -> Outcome:
        seen.append(args[-1])
        return Outcome(0, "INFO: Build completed successfully, 3 total actions\n")

    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        first = run_build({"alpha_plugin": "ok"}, {"beta_plugin": "ok"}, runner, check_gated=False)
        second = run_build({"beta_plugin": "ok"}, {"beta_plugin": "ok"}, runner, check_gated=False)
    if [r.status for r in first + second] != ["RECORD", "PASS"]:
        errors.append(f"apps: unexpected results {first + second}")
    if unknown_gated(["alpha_plugin", "beta_plugin"], {"beta_plugin": "ok"}):
        errors.append("apps: a gated plugin ok in the second app was reported unknown")
    if not unknown_gated(["alpha_plugin"], {"beta_plugin": "ok"}):
        errors.append("apps: a gated plugin no app expects ok was not reported")
    if "REPORT alpha_plugin:" not in buffer.getvalue() or "REPORT beta_plugin:" not in buffer.getvalue():
        errors.append(f"apps: the report lacks a plugin of one app: {buffer.getvalue()!r}")
    if not (ROOT / APP_DIRS[0]).is_dir() or len(set(APP_DIRS)) != len(APP_DIRS):
        errors.append(f"apps: bad app directories {APP_DIRS}")
    return errors, 5


def _self_test_expected_failure_cases() -> tuple[list[str], int]:
    """An expected failure names its issue, passes on its error and fails once the build is green."""
    errors: list[str] = []
    error = "Foo.m:3:1: error: unexpected '@' in program"
    gated, issues = parse_build_expected(
        {"alpha_plugin": {"error": error, "issue": 929}, "beta_plugin": "ok"}, "fixture"
    )
    if gated != {"alpha_plugin": error, "beta_plugin": "ok"} or issues != {"alpha_plugin": 929}:
        errors.append(f"expected failure: parsed {gated} {issues}")
    table = [
        ("fails with its error", Outcome(1, error), "PASS", "fails as expected until #929 is fixed"),
        ("now builds", Outcome(0, ""), "FAIL", "#929"),
        ("fails another way", Outcome(1, "other.m:1:1: error: x"), "FAIL", "#929"),
    ]
    for name, outcome, want_status, want_detail in table:
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            results = run_build({"alpha_plugin": "ok"}, gated, lambda _args, o=outcome: o, False, issues)
        if results[0].status != want_status or want_detail not in results[0].detail:
            errors.append(f"expected failure: {name}: got {results[0]}")
    for bad in (
        {"error": error},
        {"error": "ok", "issue": 929},
        {"error": error, "issue": "929"},
        {"error": "", "issue": 929},
        {"error": error, "issue": 929, "note": "x"},
        "",
        7,
    ):
        try:
            parse_build_expected({"alpha_plugin": bad}, "fixture")
        except SystemExit:
            continue
        errors.append(f"expected failure: the malformed entry {bad!r} was accepted")
    return errors, len(table) + 8


def self_test() -> int:
    """Exercise the build comparisons with fake outcomes; no Bazel, network or workspace needed."""
    cases = [
        ("matching ok", "ok", Outcome(0, ""), True),
        ("false ok", "ok", Outcome(1, "build refused"), False),
        ("passing refusal", "variables are not supported", Outcome(1, "Error: variables are not supported"), True),
        ("wrong exit for a refusal", "variables are not supported", Outcome(0, "variables are not supported"), False),
        ("missing refusal substring", "variables are not supported", Outcome(1, "another refusal"), False),
        ("empty refusal substring", "", Outcome(1, ""), False),
    ]
    failures = []
    for name, expected, outcome, want in cases:
        got, detail = compare(expected, outcome)
        if got != want:
            failures.append(f"{name}: expected {want}, got {got} ({detail})")
    build_failures, build_case_count = _self_test_build_cases()
    failures.extend(build_failures)
    measure_failures, measure_case_count = _self_test_measure_cases()
    failures.extend(measure_failures)
    build_case_count += measure_case_count
    failure_failures, failure_case_count = _self_test_expected_failure_cases()
    failures.extend(failure_failures)
    build_case_count += failure_case_count
    app_failures, app_case_count = _self_test_apps_cases()
    failures.extend(app_failures)
    build_case_count += app_case_count
    if failures:
        for failure in failures:
            print(f"SELF-TEST FAIL {failure}")
        return 1
    print(f"SELF-TEST OK ({len(cases) + build_case_count} cases)")
    return 0


def parse_args(argv: list[str]) -> argparse.Namespace:
    """Parse the offline self-test flag."""
    parser = argparse.ArgumentParser(description="Build the iOS plugin matrix (macOS)")
    parser.add_argument("--self-test", action="store_true", dest="self_test")
    parser.add_argument(
        "--shared-output-base",
        action="store_true",
        dest="shared",
        help="build every plugin in the one output base (faster; the report then counts only what "
        "an earlier build did not already fetch and run)",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    """Build the matrix, or run the self-test, and return the exit status."""
    args = parse_args(sys.argv[1:] if argv is None else argv)
    if args.self_test:
        return self_test()
    gated, issues = load_build_expected(BUILD_EXPECTED_PATH)
    bazel = run_bazel if args.shared else run_bazel_cold
    results: list[Result] = []
    ok_plugins: list[str] = []
    for app_dir in APP_DIRS:
        expected = load_json(ROOT / app_dir / "expected.json", f"{app_dir}/expected.json")
        ok_plugins.extend(name for name, value in expected.items() if value == "ok")
        results.extend(
            run_build(
                expected, gated, lambda build, app=app_dir: bazel(build, app), check_gated=False, issues=issues
            )
        )
    results.extend(unknown_gated(ok_plugins, gated))
    return report(results, "build")


if __name__ == "__main__":
    sys.exit(main())
