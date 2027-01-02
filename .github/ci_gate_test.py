"""Tests of ci_gate.py and ci-owners.json: unit tests with inline data, consistency with ci-inputs.json,
planted changes on the real repository files, git diff handling, and CLI behavior. Offline; standard library only."""
import fnmatch
import json
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ci_gate as g  # noqa: E402

# A commit in a linked worktree runs its hooks with GIT_DIR and GIT_INDEX_FILE set, and the tests have repositories of their own.
for name in [n for n in os.environ if n.startswith("GIT_")]:
    del os.environ[name]

DART, FLUTTER = g.FILES


def load_real():
    with open(os.path.join(g.ROOT, g.MANIFEST), encoding="utf-8") as file:
        manifest = json.load(file)
    with open(os.path.join(g.ROOT, g.OWNERS), encoding="utf-8") as file:
        owners = json.load(file)
    return manifest, owners


def unit_problems():
    """Pure-function tests with small inline manifests and owners (no git required)."""
    problems = []
    manifest = {
        "everything": {DART: [".github/workflows/dart-ci.yaml", "m/MODULE.bazel"], FLUTTER: ["m/MODULE.bazel"]},
        "keep": {DART: {"merge_group": ["kept-job"]}},
        "rules": [
            ["docs/**", "text"],
            [".github/**", "ci"],
            ["m/e2e/{w}/**", "dart:e2e/{w}"],
            ["m/sub/**", "dart:core"],
            ["m/**", "dart:core"],
        ],
        "parts": {
            DART: {
                "a": {"job": "job-a", "reads": ["dart:e2e/foo"]},
                "b": {"job": "job-b", "only": "main", "reads": ["dart:e2e/*"]},
                "c": {"job": "job-c", "only": "main", "reads": ["dart:e2e/foo"]},
                "p": {"job": "push-only", "only": "push", "reads": ["dart:e2e/*"]},
                "k": {"job": "kept-job", "only": "main", "reads": ["dart:e2e/*"]},
            },
            FLUTTER: {
                "u": {"job": "unit-tests", "reads": []},
            },
        },
    }
    owners = {
        "core_areas": {"dart:core": "dart/core"},
        "subsystems": [["m/sub/special/**", "dart/special"]],
        "by_reads": ["dart:e2e/*"],
        "full": ["ci"],
        "gate": {DART: ["job-a", "job-b"], FLUTTER: ["unit-tests"]},
        "starts": {
            "text": {},
            "dart/core": {DART: ["job-a", "job-b"], FLUTTER: ["unit-tests"]},
            "dart/special": {DART: ["job-a"]},
        },
    }

    def check(name, want, got):
        if want != got:
            problems.append(f"unit: {name}: wanted {want!r}, got {got!r}")

    # Empty diff skips every selectable job (not push-only, not kept-job).
    empty = g.compute_plan(DART, [], manifest, owners)
    check("empty selectable", ["job-a", "job-b", "job-c"], empty.selectable)
    check("empty runs", [], empty.runs)
    check("empty skip", ["job-a", "job-b", "job-c"], empty.skip)
    check("empty full", None, empty.full)

    # Docs only runs nothing.
    docs = g.compute_plan(DART, ["docs/a.md"], manifest, owners)
    check("docs runs", [], docs.runs)
    check("docs skip", ["job-a", "job-b", "job-c"], docs.skip)

    # Subsystem overrides core_areas; non-gate selectable job-c is skipped.
    sub = g.compute_plan(DART, ["m/sub/special/x.bzl"], manifest, owners)
    check("subsystem runs", ["job-a"], sub.runs)
    check("subsystem skip", ["job-b", "job-c"], sub.skip)
    check("subsystem dart->flutter empty", [], g.compute_plan(FLUTTER, ["m/sub/special/x.bzl"], manifest, owners).runs)

    # Core fallback when no subsystem matches.
    core = g.compute_plan(DART, ["m/sub/other.bzl"], manifest, owners)
    check("core runs", ["job-a", "job-b"], core.runs)
    check("core skip", ["job-c"], core.skip)

    # by_reads respects gate and skips non-gate selectable job-c.
    e2e = g.compute_plan(DART, ["m/e2e/foo/BUILD"], manifest, owners)
    check("by_reads runs", ["job-a", "job-b"], e2e.runs)
    check("by_reads skip", ["job-c"], e2e.skip)
    e2e_bar = g.compute_plan(DART, ["m/e2e/bar/BUILD"], manifest, owners)
    check("by_reads glob only", ["job-b"], e2e_bar.runs)

    # FULL reasons.
    full_ev = g.compute_plan(DART, ["docs/a.md", "m/MODULE.bazel"], manifest, owners)
    check("full everything", ("m/MODULE.bazel", "an input of every job"), full_ev.full)
    check("full everything skip", [], full_ev.skip)
    full_ev_text = "\n".join(g.format_summary(full_ev))
    check("full everything summary", True, "m/MODULE.bazel" in full_ev_text and "an input of every job" in full_ev_text)

    full_star = g.compute_plan(DART, ["unknown.txt"], manifest, owners)
    check("full star", ("unknown.txt", "no rule gives it an area"), full_star.full)

    full_ci = g.compute_plan(DART, [".github/x.sh"], manifest, owners)
    check("full ci", (".github/x.sh", "its area ci means every job"), full_ci.full)

    no_owner_manifest = {**manifest, "rules": [["orphan/**", "orphan"], *manifest["rules"]]}
    full_owner = g.compute_plan(DART, ["orphan/a"], no_owner_manifest, owners)
    check("full no owner", ("orphan/a", "no owner for tag orphan"), full_owner.full)

    # Summary caps paths per tag at 3.
    many = g.compute_plan(DART, ["m/sub/special/1", "m/sub/special/2", "m/sub/special/3", "m/sub/special/4"], manifest, owners)
    text = "\n".join(g.format_summary(many))
    check("summary heading", True, text.startswith("### Gate: 1 of 3 jobs run"))
    check("summary caps at 3", True, "m/sub/special/3" in text and "m/sub/special/4" not in text and "+1 more" in text)

    # verify_plan uses the same plan.
    errs, _ = g.verify_plan(
        DART, ["m/sub/special/x.bzl"], manifest, owners, ["job-b", "job-c"],
        {"job-b": {"result": "skipped"}, "job-c": {"result": "success"}},
    )
    check("verify ok", [], errs)
    errs, _ = g.verify_plan(DART, ["m/sub/special/x.bzl"], manifest, owners, ["job-a"], {"job-a": {"result": "skipped"}})
    check("verify skipped wrong job", 1, len(errs))
    errs, _ = g.verify_plan(DART, ["m/sub/special/x.bzl"], manifest, owners, ["job-b"], {"job-b": {"result": "failure"}})
    check("verify failed job", 1, len(errs))
    errs, _ = g.verify_plan(DART, ["m/MODULE.bazel"], manifest, owners, ["job-b"], {"job-b": {"result": "skipped"}})
    check("verify full rejects skip", True, len(errs) == 1 and "FULL" in errs[0])

    # pipeline match wins over everything and over area; "*" gives FULL for that workflow only; first match wins.
    pipe_owners = {
        **owners,
        "pipeline": [
            [".github/workflows/dart-ci.yaml", "ci/wf"],
            [".github/workflows/**", "ci/other"],
            [".github/first.py", "ci/first"],
            [".github/first.py", "ci/wf"],
            [".github/none.py", "ci/none"],
        ],
        "starts": {
            **owners["starts"],
            "ci/wf": {DART: "*"},
            "ci/first": {DART: ["job-a"]},
            "ci/other": {DART: ["job-b"]},
            "ci/none": {},
        },
    }
    pipe_dart = g.compute_plan(DART, [".github/workflows/dart-ci.yaml"], manifest, pipe_owners)
    check("pipeline * dart full", (".github/workflows/dart-ci.yaml", "its owner ci/wf starts every job"), pipe_dart.full)
    check("pipeline * dart skip", [], pipe_dart.skip)
    pipe_dart_text = "\n".join(g.format_summary(pipe_dart))
    check("pipeline * summary", True, ".github/workflows/dart-ci.yaml" in pipe_dart_text and "ci/wf" in pipe_dart_text)
    pipe_flutter = g.compute_plan(FLUTTER, [".github/workflows/dart-ci.yaml"], manifest, pipe_owners)
    check("pipeline * flutter full", None, pipe_flutter.full)
    check("pipeline * flutter runs", [], pipe_flutter.runs)
    pipe_first = g.compute_plan(DART, [".github/first.py"], manifest, pipe_owners)
    check("pipeline first match wins", ["job-a"], pipe_first.runs)
    check("pipeline summary tag", True, "`ci/first` (`.github/first.py`)" in "\n".join(g.format_summary(pipe_first)))
    pipe_none = g.compute_plan(DART, [".github/none.py"], manifest, pipe_owners)
    check("pipeline no workflow entry full", None, pipe_none.full)
    check("pipeline no workflow entry runs", [], pipe_none.runs)
    # Path with no pipeline match behaves as before.
    check("pipeline fallthrough ci", (".github/x.sh", "its area ci means every job"), g.compute_plan(DART, [".github/x.sh"], manifest, pipe_owners).full)
    check("pipeline fallthrough everything", ("m/MODULE.bazel", "an input of every job"), g.compute_plan(DART, ["m/MODULE.bazel"], manifest, pipe_owners).full)

    # Validation rejects unknown workflow, missing keys, non-selectable jobs, starts jobs missing from gate, and bad pipeline data.
    bad_cases = [
        ("unknown workflow", "nope.yaml", manifest, owners),
        ("missing rules", DART, {k: v for k, v in manifest.items() if k != "rules"}, owners),
        ("missing gate", DART, manifest, {k: v for k, v in owners.items() if k != "gate"}),
        ("unknown job in gate", DART, manifest, {**owners, "gate": {**owners["gate"], DART: ["job-a", "no-such-job"]}}),
        ("push-only job in gate", DART, manifest, {**owners, "gate": {**owners["gate"], DART: ["job-a", "push-only"]}}),
        ("kept job in gate", DART, manifest, {**owners, "gate": {**owners["gate"], DART: ["job-a", "kept-job"]}}),
        ("starts job not in gate", DART, manifest, {**owners, "starts": {**owners["starts"], "dart/special": {DART: ["job-c"]}}}),
        ("windows job in gate", DART, manifest, {**owners, "windows": {DART: [["m/**", "job-a"]]}}),
        ("windows unknown job", DART, manifest, {**owners, "windows": {DART: [["m/**", "ghost"]]}}),
        ("starts unknown job", DART, manifest, {**owners, "starts": {**owners["starts"], "dart/special": {DART: ["ghost"]}}}),
        ("starts invalid string", DART, manifest, {**owners, "starts": {**owners["starts"], "dart/special": {DART: "all"}}}),
        ("starts null value", DART, manifest, {**owners, "starts": {**owners["starts"], "dart/special": {DART: None}}}),
        ("pipeline not a list", DART, manifest, {**owners, "pipeline": {}}),
        ("pipeline wrong arity", DART, manifest, {**owners, "pipeline": [[".github/a.py"]]}),
        ("pipeline non-string item", DART, manifest, {**owners, "pipeline": [[".github/a.py", 1]]}),
        ("pipeline uses {w}", DART, manifest, {**owners, "pipeline": [[".github/{w}.py", "text"]]}),
        ("pipeline unknown tag", DART, manifest, {**owners, "pipeline": [[".github/a.py", "ci/missing"]]}),
    ]
    for name, wf, man, own in bad_cases:
        try:
            g.compute_plan(wf, [], man, own)
            problems.append(f"unit: {name}: expected ValueError")
        except ValueError:
            pass
    return problems


def real_files_problems():
    """Check that the repository's ci-owners.json agrees with ci-inputs.json."""
    manifest, owners = load_real()
    problems = []
    for workflow in g.FILES:
        selectable = set(g.selectable_jobs(manifest, workflow))
        gate = owners["gate"].get(workflow)
        if gate is None:
            problems.append(f"owners: `gate` missing {workflow}")
            continue
        gate_set = set(gate)
        for job in gate:
            if job not in selectable:
                problems.append(f"owners: `gate[{workflow}]` names non-selectable job `{job}`")
        for tag, mapping in owners["starts"].items():
            jobs = mapping.get(workflow, [])
            if jobs == "*":
                continue
            for job in jobs:
                if job not in selectable:
                    problems.append(f"owners: `starts[{tag}][{workflow}]` names non-selectable job `{job}`")
                if job not in gate_set:
                    problems.append(f"owners: `starts[{tag}][{workflow}]` names job `{job}` not in `gate[{workflow}]`")

    starts = owners["starts"]
    core_areas = owners["core_areas"]
    by_reads = owners["by_reads"]
    full_tags = set(owners.get("full", []))

    for rule, sub in owners["subsystems"]:
        if sub not in starts:
            problems.append(f"owners: subsystem `{sub}` (rule `{rule}`) is not a key of `starts`")
    done = subprocess.run(["git", "-C", g.ROOT, "ls-files", "-z"], check=True, capture_output=True)
    tracked = [p for p in done.stdout.decode("utf-8", errors="surrogateescape").split("\0") if p]
    for rule, tag in owners.get("pipeline", []):
        if tag not in starts:
            problems.append(f"owners: pipeline `{tag}` (rule `{rule}`) is not a key of `starts`")
        compiled = g.pattern(rule)
        if not any(compiled.fullmatch(path) for path in tracked):
            problems.append(f"owners: pipeline rule `{rule}` matches no tracked file")
    for area, tag in core_areas.items():
        if tag not in starts:
            problems.append(f"owners: core area `{area}` maps to `{tag}`, which is not a key of `starts`")

    for rule, area in manifest["rules"]:
        normalized = area.replace("{w}", "*")
        known = (
            normalized in core_areas
            or any(fnmatch.fnmatchcase(normalized, pat) for pat in by_reads)
            or normalized in starts
            or normalized in full_tags
        )
        if not known:
            problems.append(f"owners: rule `[{rule}, {area}]` gives area `{area}` with no owner entry")
    return problems


def planted_problems():
    """Planted changes against the real ci-inputs.json and ci-owners.json."""
    manifest, owners = load_real()
    problems = []

    def plan(workflow, paths):
        return g.compute_plan(workflow, paths, manifest, owners)

    def expect_full(name, paths, workflow, reason_part):
        got = plan(workflow, paths)
        if not got.full or got.skip:
            problems.append(f"planted: {name} ({workflow}): expected FULL, got runs={got.runs}, skip={got.skip}")
        elif reason_part not in got.full[1]:
            problems.append(f"planted: {name} ({workflow}): expected reason containing {reason_part!r}, got {got.full!r}")

    # Docs-only change runs nothing in both workflows.
    for wf in g.FILES:
        got = plan(wf, ["docs/planted.md"])
        if got.full or got.runs:
            problems.append(f"planted: docs-only ({wf}): expected nothing, got full={got.full}, runs={got.runs}")

    # Documentation files with real readers start only the jobs that run those tests.
    doc_cases = [
        ("README.md", [], []),
        ("docs/public-api.md", [], []),
        ("docs/snippet_check.py", ["snippet-tests"], ["snippet-tests"]),
        ("rules_dart/README.md", ["snippet-tests"], []),
        ("rules_dart/docs/ARCHITECTURE.md", [], []),
        ("rules_dart/docs/troubleshooting.md", ["test", "test-windows"], []),
        ("rules_dart/docs/api/defs.md", ["test", "test-windows"], []),
        ("rules_dart/docs/api.txt", ["test", "test-windows"], []),
        ("rules_flutter/README.md", [], ["snippet-tests", "unit-tests"]),
        ("rules_flutter/docs/migrate-ios.md", [], []),
        ("rules_flutter/docs/migrating.md", [], ["snippet-tests"]),
        ("rules_flutter/docs/side-by-side.md", [], ["snippet-tests"]),
        ("rules_flutter/docs/troubleshooting.md", [], ["unit-tests"]),
        ("rules_flutter/docs/ide.md", [], ["unit-tests"]),
        ("rules_flutter/docs/release-pipelines.md", [], ["unit-tests"]),
        ("rules_flutter/docs/snippets/release-pipelines/attest.sh", [], ["unit-tests"]),
        ("rules_flutter/docs/desktop-packaging.md", [], ["unit-tests"]),
        ("rules_flutter/docs/snippets/desktop-packaging/linux_deb_loads.bzl", [], ["unit-tests"]),
        ("rules_flutter/docs/crash-symbols.md", [], ["unit-tests"]),
        ("rules_flutter/docs/snippets/crash-symbols/upload_sentry_symbols.sh", [], ["unit-tests"]),
        ("rules_flutter/docs/api/defs.md", [], ["unit-tests"]),
        ("rules_flutter/docs/api.txt", [], ["unit-tests"]),
    ]
    for path, want_dart, want_flutter in doc_cases:
        for wf, want in ((DART, want_dart), (FLUTTER, want_flutter)):
            got = plan(wf, [path])
            if got.full or got.runs != want:
                problems.append(f"planted: {path} ({wf}): expected {want}, got full={got.full}, runs={got.runs}")

    # PR 1367's combined three-file change starts only Flutter's unit-tests and snippet-tests.
    pr1367 = ["rules_flutter/README.md", "rules_flutter/docs/migrate-ios.md", "rules_flutter/docs/migrating.md"]
    for wf, want in ((DART, []), (FLUTTER, ["snippet-tests", "unit-tests"])):
        got = plan(wf, pr1367)
        if got.full or got.runs != want:
            problems.append(f"planted: PR 1367 ({wf}): expected {want}, got full={got.full}, runs={got.runs}")

    # flutter_android_application.bzl runs e2e-linux-android and not e2e-linux-small in Flutter CI, nothing in Dart CI.
    android_path = ["rules_flutter/flutter/private/flutter_android_application.bzl"]
    got_f = plan(FLUTTER, android_path)
    if got_f.full or "e2e-linux-android" not in got_f.runs or "e2e-linux-small" in got_f.runs:
        problems.append(f"planted: flutter_android_application.bzl ({FLUTTER}): got full={got_f.full}, runs={got_f.runs}")
    got_d = plan(DART, android_path)
    if got_d.full or got_d.runs:
        problems.append(
            f"planted: flutter_android_application.bzl ({DART}): expected nothing, got full={got_d.full}, runs={got_d.runs}"
        )

    # Also verify the other planted subsystem patterns.
    for path in ["rules_flutter/flutter/private/android_model/foo.bzl", "rules_flutter/flutter/android.bzl"]:
        got = plan(FLUTTER, [path])
        if got.full or "e2e-linux-android" not in got.runs or "e2e-linux-small" in got.runs:
            problems.append(f"planted: {path} ({FLUTTER}): got full={got.full}, runs={got.runs}")

    # rules_dart/dart/pub/... runs test in Dart CI and unit-tests in Flutter CI.
    pub_path = ["rules_dart/dart/pub/extensions.bzl"]
    got_d = plan(DART, pub_path)
    if got_d.full or "test" not in got_d.runs:
        problems.append(f"planted: dart/pub ({DART}): expected `test` to run, got full={got_d.full}, runs={got_d.runs}")
    got_f = plan(FLUTTER, pub_path)
    if got_f.full or "unit-tests" not in got_f.runs:
        problems.append(f"planted: dart/pub ({FLUTTER}): expected `unit-tests` to run, got full={got_f.full}, runs={got_f.runs}")

    # rules_dart/MODULE.bazel is FULL.
    for wf in g.FILES:
        expect_full("rules_dart/MODULE.bazel", ["rules_dart/MODULE.bazel"], wf, "an input of every job")

    # .github/workflows/dart-ci.yaml is FULL in Dart CI and starts nothing in Flutter CI.
    expect_full(".github/workflows/dart-ci.yaml", [".github/workflows/dart-ci.yaml"], DART, "its owner ci/dart-workflow starts every job")
    got_f = plan(FLUTTER, [".github/workflows/dart-ci.yaml"])
    if got_f.full or got_f.runs:
        problems.append(f"planted: dart-ci.yaml ({FLUTTER}): expected nothing, got full={got_f.full}, runs={got_f.runs}")

    # .github/workflows/flutter-ci.yaml is FULL in Flutter CI and starts exactly ops-tests in Dart CI.
    expect_full(".github/workflows/flutter-ci.yaml", [".github/workflows/flutter-ci.yaml"], FLUTTER, "its owner ci/flutter-workflow starts every job")
    got_d = plan(DART, [".github/workflows/flutter-ci.yaml"])
    if got_d.full or got_d.runs != ["ops-tests"]:
        problems.append(f"planted: flutter-ci.yaml ({DART}): expected ['ops-tests'], got full={got_d.full}, runs={got_d.runs}")

    # A path under rules_dart/e2e/hello_world/ runs test in Dart CI and not test-windows-main.
    hw = plan(DART, ["rules_dart/e2e/hello_world/BUILD.bazel"])
    if hw.full or "test" not in hw.runs or "test-windows-main" in hw.runs:
        problems.append(f"planted: hello_world ({DART}): got full={hw.full}, runs={hw.runs}")

    # An unknown top-level file is FULL.
    for wf in g.FILES:
        expect_full("unknown top-level file", ["planted_unknown.txt"], wf, "no rule gives it an area")

    # .github/ci-owners.json is area `owners`, which starts nothing (not FULL).
    for wf in g.FILES:
        got = plan(wf, [".github/ci-owners.json"])
        if got.full or got.runs:
            problems.append(f"planted: ci-owners.json ({wf}): expected nothing, got full={got.full}, runs={got.runs}")

    # .github/ci-inputs.json and .github/ci_gate.py are pipeline `ci/selection` -> start nothing in both.
    for path in [".github/ci-inputs.json", ".github/ci_gate.py"]:
        for wf in g.FILES:
            got = plan(wf, [path])
            if got.full or got.runs:
                problems.append(f"planted: {path} ({wf}): expected nothing, got full={got.full}, runs={got.runs}")

    # .github/workflows/push_skip.sh (not in pipeline) is still FULL in both.
    for wf in g.FILES:
        expect_full("push_skip.sh", [".github/workflows/push_skip.sh"], wf, "its area ci means every job")

    # .github/ci-inputs.json together with rules_dart/dart/defs.bzl starts what defs.bzl alone starts.
    defs_path = ["rules_dart/dart/defs.bzl"]
    for wf in g.FILES:
        alone = plan(wf, defs_path)
        both = plan(wf, [".github/ci-inputs.json", *defs_path])
        if both.full != alone.full or both.runs != alone.runs or both.skip != alone.skip:
            problems.append(
                f"planted: ci-inputs.json + defs.bzl ({wf}): wanted full={alone.full}, runs={alone.runs}, skip={alone.skip}; "
                f"got full={both.full}, runs={both.runs}, skip={both.skip}"
            )

    # Example workspaces start only their own workflow's `examples` job.
    for path, want_dart, want_flutter in (
        ("examples/dart_server/BUILD.bazel", ["examples"], []),
        ("examples/flutter_app/lib/main.dart", [], ["examples"]),
    ):
        for wf, want in ((DART, want_dart), (FLUTTER, want_flutter)):
            got = plan(wf, [path])
            if got.full or got.runs != want:
                problems.append(f"planted: {path} ({wf}): expected {want}, got full={got.full}, runs={got.runs}")

    # Rules files that start `snippet-tests` also start `examples`.
    for path, expected_wfs in (
        ("rules_dart/dart/defs.bzl", (DART, FLUTTER)),
        ("rules_flutter/flutter/defs.bzl", (FLUTTER,)),
    ):
        for wf in expected_wfs:
            got = plan(wf, [path])
            if got.full or "snippet-tests" not in got.runs or "examples" not in got.runs:
                problems.append(
                    f"planted: {path} ({wf}): expected both snippet-tests and examples, got full={got.full}, runs={got.runs}"
                )

    problems += windows_problems(manifest, owners)

    # An unclaimed file in .github/ has area `ci` -> FULL.
    for wf in g.FILES:
        expect_full(".github/gate_planted.sh", [".github/gate_planted.sh"], wf, "its area ci means every job")

    return problems


def windows_problems(manifest, owners):
    """The Windows parts of the merge queue (`windows` in ci-owners.json): the pull requests whose faults reached main."""
    problems = []
    jobs = {job for _, job in owners["windows"][DART]}
    parts = {
        name: own["job"] for name, own in manifest["parts"][DART].items() if own["job"] in jobs
    }
    if len(parts) > 4:
        problems.append(f"windows: a merge group could start {len(parts)} added Windows parts, the limit is 4")

    def shards(paths):
        got = g.compute_plan(DART, paths, manifest, owners)
        if got.full:
            return f"FULL ({got.full[0]})"
        return sorted(int(name.rsplit(" ", 1)[1].rstrip(")")) for name, job in parts.items() if job in got.runs)

    tools = "rules_dart/dart/private/tools/"
    # The changed files of the pull requests, less those that start nothing on Windows (tests of the rules, docs).
    pr1504 = ["rules_dart/dart/private/dart_binary.bzl", "rules_dart/dart/private/dart_test.bzl", "rules_dart/dart/toolchain.bzl",
              "rules_dart/dart/tests/vm_options_fixture/vm_options_run_test.dart", "rules_dart/docs/api.txt"]
    pr1504 += [tools + name for name in ("BUILD.bazel", "kernel_launcher.dart", "quiet_vm.dart", "snapshot_launcher.bat.tpl",
                                          "snapshot_launcher.sh.tpl", "test_runner.dart", "vm_options.dart")]
    pr1514 = [tools + name for name in ("analysis_baseline.dart", "analysis_cache.dart", "analysis_cache_test.dart")]
    pr1524 = [tools + name for name in ("test_runner.dart", "test_runner_fixture.dart", "test_runner_test.dart")]
    pr1524 += ["rules_dart/docs/testing.md", "rules_dart/e2e/dart_test_pkg/BUILD.bazel", "rules_dart/e2e/dart_test_pkg/e2e.yaml",
               "rules_dart/e2e/dart_test_pkg/test/exit_test.dart"]
    cases = [
        # (name, files, the shards that failed on main, every added shard that starts)
        ("#1504", pr1504, [15, 21], [15, 21, 26]),
        ("#1514", pr1514, [23], [23]),
        ("#1524", pr1524, [26], [26]),
        ("a .bat template", [tools + "snapshot_launcher.bat.tpl"], [], [15, 21, 26]),
        ("an SDK file", ["rules_dart/dart/private/sdk_repository.bzl"], [], [15, 21]),
        ("docs", ["rules_dart/docs/testing.md"], [], []),
        ("a library rule", ["rules_dart/dart/private/dart_library.bzl"], [], []),
        ("a test of the rules", ["rules_dart/dart/tests/kernel_test.bzl"], [], []),
        ("an e2e workspace", ["rules_dart/e2e/hello_world/BUILD.bazel"], [], []),
    ]
    for name, paths, failed, want in cases:
        got = shards(paths)
        if got != want or not set(failed) <= set(want):
            problems.append(f"windows: {name}: expected shards {want} (failed on main: {failed}), got {got}")
    return problems


def git_diff_problems():
    """Test changed_paths() against a temporary git repo with rename, delete, and a filename containing a space."""
    problems = []
    clean_env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    clean_env.update(
        {
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_SYSTEM": os.devnull,
            "GIT_AUTHOR_NAME": "test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "test",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }
    )
    with tempfile.TemporaryDirectory() as root:
        def git(*args):
            done = subprocess.run(
                ["git", "-C", root, *args], check=True, capture_output=True, text=True, env=clean_env
            )
            return done.stdout.strip()

        def write(rel, content):
            full = os.path.join(root, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w", encoding="utf-8") as out:
                out.write(content)

        git("init", "-q", "-b", "main")
        write("old name.txt", "same content for rename detection\n")
        write("delete me.txt", "gone soon\n")
        git("add", "-A")
        git("commit", "-q", "-m", "first")
        base = git("rev-parse", "HEAD")

        git("mv", "old name.txt", "new name.txt")
        os.remove(os.path.join(root, "delete me.txt"))
        write("a space/file with space.txt", "hello\n")
        git("add", "-A")
        git("commit", "-q", "-m", "second")
        head = git("rev-parse", "HEAD")

        got = set(g.changed_paths(root, base, head))
        want = {"old name.txt", "new name.txt", "delete me.txt", "a space/file with space.txt"}
        if got != want:
            problems.append(f"git_diff: wanted {sorted(want)}, got {sorted(got)}")
    return problems


def cli_problems():
    """Verify --plan emits nothing on stdout and exits non-zero on invalid JSON or unknown workflow."""
    problems = []
    script = os.path.join(g.HERE, "ci_gate.py")
    with tempfile.TemporaryDirectory() as tmp:
        bad = os.path.join(tmp, "bad.json")
        with open(bad, "w", encoding="utf-8") as out:
            out.write("{not valid json")
        cases = [
            ("unknown workflow", ["--plan", "other.yaml", "--base", "HEAD"]),
            ("invalid json", ["--plan", DART, "--base", "HEAD", "--owners", bad]),
            ("missing file", ["--plan", DART, "--base", "HEAD", "--owners", os.path.join(tmp, "missing.json")]),
            ("missing base", ["--plan", DART]),
        ]
        for name, args in cases:
            done = subprocess.run([sys.executable, "-I", script, *args], capture_output=True, text=True)
            if done.returncode == 0 or done.stdout:
                problems.append(
                    f"cli: {name}: expected non-zero exit and empty stdout, got rc={done.returncode}, stdout={done.stdout!r}"
                )
        # Verify CLI mode on an empty diff (HEAD..HEAD skips every selectable job).
        verify_ok = subprocess.run(
            [sys.executable, "-I", script, "--verify", FLUTTER, "--base", "HEAD", "--head", "HEAD"],
            env={**os.environ, "SKIP": json.dumps(["unit-tests"]), "NEEDS": json.dumps({"unit-tests": {"result": "skipped"}})},
            capture_output=True,
            text=True,
        )
        if verify_ok.returncode != 0 or verify_ok.stdout:
            problems.append(
                f"cli: verify ok: rc={verify_ok.returncode}, stdout={verify_ok.stdout!r}, stderr={verify_ok.stderr!r}"
            )
        verify_bad = subprocess.run(
            [sys.executable, "-I", script, "--verify", FLUTTER, "--base", "HEAD", "--head", "HEAD"],
            env={**os.environ, "SKIP": json.dumps(["unit-tests"]), "NEEDS": json.dumps({"unit-tests": {"result": "failure"}})},
            capture_output=True,
            text=True,
        )
        if verify_bad.returncode != 1 or "::error title=Left out by mistake::" not in verify_bad.stdout:
            problems.append(
                f"cli: verify bad: rc={verify_bad.returncode}, stdout={verify_bad.stdout!r}, stderr={verify_bad.stderr!r}"
            )
    return problems


def main():
    problems = unit_problems() + real_files_problems() + planted_problems() + git_diff_problems() + cli_problems()
    print("\n".join(problems) if problems else "ok: ci-gate unit, owners, planted changes, git diff, and cli checks")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
