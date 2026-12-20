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

    # Validation rejects unknown workflow, missing keys, non-selectable jobs, and starts jobs missing from gate.
    bad_cases = [
        ("unknown workflow", "nope.yaml", manifest, owners),
        ("missing rules", DART, {k: v for k, v in manifest.items() if k != "rules"}, owners),
        ("missing gate", DART, manifest, {k: v for k, v in owners.items() if k != "gate"}),
        ("unknown job in gate", DART, manifest, {**owners, "gate": {**owners["gate"], DART: ["job-a", "no-such-job"]}}),
        ("push-only job in gate", DART, manifest, {**owners, "gate": {**owners["gate"], DART: ["job-a", "push-only"]}}),
        ("kept job in gate", DART, manifest, {**owners, "gate": {**owners["gate"], DART: ["job-a", "kept-job"]}}),
        ("starts job not in gate", DART, manifest, {**owners, "starts": {**owners["starts"], "dart/special": {DART: ["job-c"]}}}),
        ("starts unknown job", DART, manifest, {**owners, "starts": {**owners["starts"], "dart/special": {DART: ["ghost"]}}}),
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
            for job in mapping.get(workflow, []):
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

    # .github/workflows/dart-ci.yaml is FULL.
    for wf in g.FILES:
        expect_full(".github/workflows/dart-ci.yaml", [".github/workflows/dart-ci.yaml"], wf, "an input of every job")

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

    # .github/ci_gate.py is in everything -> FULL.
    for wf in g.FILES:
        expect_full("ci_gate.py", [".github/ci_gate.py"], wf, "an input of every job")

    # An unclaimed file in .github/ has area `ci` -> FULL.
    for wf in g.FILES:
        expect_full(".github/gate_planted.sh", [".github/gate_planted.sh"], wf, "its area ci means every job")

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
