"""Guard the example Android pin workflow (`rules_flutter/docs/android-model.md`, "Keep the pin fresh").

The example workflow lives under `e2e/android_example/.github/workflows`, where GitHub never runs it, so it is checked
statically instead: it parses as YAML, every external action is pinned to a full commit SHA, the Bazel pin commands are
the exact ones the guide names (and their targets exist in rules_flutter / the example workspace), and the doc block
equals the checked-in file. The doc comparison script also runs from a CI workflow, not only as a pre-commit hook.

Run: python .github/android_pin_workflow_test.py   (needs PyYAML; the pre-commit hook installs it)
"""

import re
import subprocess
import sys
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
DOC = ROOT / "rules_flutter/docs/android-model.md"
WORKFLOW = (
    ROOT / "rules_flutter/e2e/android_example/.github/workflows/refresh-android-pin.yml"
)
EXAMPLE_BUILD = ROOT / "rules_flutter/e2e/android_example/BUILD.bazel"
ANDROID_BZL = ROOT / "rules_flutter/flutter/android.bzl"
PIN_BZL = ROOT / "rules_flutter/flutter/private/android_model/pin.bzl"
DOC_TEST = (
    ROOT
    / "rules_flutter/flutter/private/android_model/testing/android_pin_workflow_doc_test.sh"
)
WORKFLOWS = ROOT / ".github/workflows"
COMMANDS = {
    "bazel run //:android_pin",
    "bazel run //:android_pin -- --check",
}
SHA_PIN = re.compile(r"^[^@\s]+@[0-9a-f]{40}$")


def uses_values(node):
    """Every `uses:` value in a workflow mapping or list."""
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "uses":
                yield value
            else:
                yield from uses_values(value)
    elif isinstance(node, list):
        for item in node:
            yield from uses_values(item)


def run_commands(workflow):
    """Every `bazel run` command in the workflow's run steps, whitespace-normalised."""
    out = []

    def walk(node):
        if isinstance(node, dict):
            for key, value in node.items():
                if key == "run" and isinstance(value, str):
                    for match in re.finditer(r"\bbazel\s+run\s+[^\n;&|#]+", value):
                        out.append(" ".join(match.group(0).split()))
                else:
                    walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(workflow)
    return out


def doc_section():
    text = DOC.read_text(encoding="utf-8")
    match = re.search(r"(?ms)^## Keep the pin fresh\n(.*?)(?=^## |\Z)", text)
    if match is None:
        raise AssertionError(
            "docs/android-model.md has no `## Keep the pin fresh` section"
        )
    return match.group(1)


class RealTreeTest(unittest.TestCase):
    def setUp(self):
        self.workflow = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))

    def test_every_uses_is_pinned_to_a_full_commit_sha(self):
        uses = list(uses_values(self.workflow))
        self.assertTrue(uses, "the example workflow has no `uses:` actions")
        for value in uses:
            with self.subTest(uses=value):
                if value.startswith("./"):
                    continue
                self.assertRegex(value, SHA_PIN)

    def test_the_commands_are_the_documented_ones(self):
        commands = run_commands(self.workflow)
        self.assertEqual(
            len(commands),
            len(set(commands)),
            f"repeated Bazel command in the workflow: {commands}",
        )
        self.assertEqual(set(commands), COMMANDS)
        prose = doc_section().split("```yaml", 1)[0]
        for command in COMMANDS:
            with self.subTest(command=command):
                self.assertIn(f"`{command}`", prose)

    def test_the_targets_exist_in_rules_flutter_and_the_example(self):
        example = EXAMPLE_BUILD.read_text(encoding="utf-8")
        pin = PIN_BZL.read_text(encoding="utf-8")
        android = ANDROID_BZL.read_text(encoding="utf-8")
        self.assertRegex(pin, r"def flutter_android_pin\(name = \"android_pin\"")
        self.assertRegex(android, r"(?m)^flutter_android_pin = _flutter_android_pin$")
        for command in COMMANDS:
            match = re.fullmatch(
                r"bazel run //(?::[A-Za-z0-9_.-]+)(?: -- --check)?", command
            )
            self.assertIsNotNone(match, command)
            target = command.split()[2].rsplit(":", 1)[1]
            with self.subTest(target=target):
                self.assertRegex(
                    example, rf"flutter_android_pin\(\s*name = \"{re.escape(target)}\""
                )

    def test_the_doc_block_equals_the_workflow_and_ci_runs_that_check(self):
        done = subprocess.run(
            ["bash", str(DOC_TEST)],
            cwd=ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        relative = DOC_TEST.relative_to(ROOT).as_posix()
        runners = [
            path.name
            for path in sorted(WORKFLOWS.glob("*.y*ml"))
            if relative in path.read_text(encoding="utf-8")
        ]
        self.assertTrue(
            runners,
            f"no CI workflow runs {relative}; a pre-commit hook alone is not enough",
        )


class SyntheticTest(unittest.TestCase):
    def test_an_unpinned_action_is_rejected(self):
        for value in (
            "actions/checkout@v4",
            "actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83d",
            "actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd-extra",
        ):
            with self.subTest(uses=value):
                self.assertNotRegex(value, SHA_PIN)
        self.assertRegex(
            "actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd", SHA_PIN
        )

    def test_commands_come_from_run_steps(self):
        workflow = {
            "jobs": {
                "j": {
                    "steps": [
                        {
                            "run": "flutter pub get\nbazel run //:android_pin -- --check\n"
                        }
                    ]
                }
            }
        }
        self.assertEqual(
            run_commands(workflow), ["bazel run //:android_pin -- --check"]
        )


if __name__ == "__main__":
    sys.exit(
        0
        if unittest.main(argv=[sys.argv[0], "-v"], exit=False).result.wasSuccessful()
        else 1
    )
