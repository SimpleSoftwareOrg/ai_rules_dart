#!/usr/bin/env python3
"""Ties the 'For coding agents' blocks in cli-parity.md to CI e2e workspaces.

For each cli-parity.md page, every `bazel ...` command in the `## For coding
agents` fenced block must either map to a specific CI `e2e.yaml` (or workflow
step) that runs a matching command, or appear in `not_run` with a non-empty
reason.

Matching rule:
1. Strip any optional trailing `[-- <args>]` bracketed hint from the doc
   command.
2. Split tokens on the first `--` into `head` (the Bazel invocation) and
   `after` (arguments forwarded to the executable target).
3. From `head`, take `verb = head[1]` and the first non-flag positional token
   as `target` (skipping `-...` tokens and the value token after space-separated
   value flags such as `-c dbg`).
4. Require exact equality on `verb` and `target`. Target matching is strict:
   `//:android_pin` does not match `//initscripts:android_pin`, and
   `//:gazelle` does not match `//:gazelle_without_plugin_facts`.
5. Flags in `head` may differ, and extra `after` args are allowed in the CI
   command.
6. For the generic SDK wrapper `@rules_dart//dart`, also require the first
   non-placeholder token in `after` to match so `-- analyze` does not satisfy
   `-- pub`.
7. Tokens matching `<...>` (such as `<pkg>` or `<device>`) are placeholders
   that match any single argument token.
8. When a workspace has no root-package target for a `//:<name>` placeholder in
   the doc block, its `e2e` mapping entry may include a third element
   `{"target_in_workspace": "//pkg:name"}` naming the exact label that
   workspace runs. Matching stays strict against that label and is checked
   against the mapped `e2e.yaml`.

`//:app` in `rules_dart/docs/cli-parity.md` matches the literal target
`//:app` in `rules_dart/e2e/other_sdk/e2e.yaml`, so no target wildcarding is
needed.

Run from the repository root: `python3 -I docs/cli_parity_test.py`.
Standard library only.
"""

import os
import re
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Space-separated Bazel flags whose value is the next token rather than a target.
_VALUE_FLAGS = frozenset({"-c", "--compilation_mode", "--output_groups", "--target_pattern_file"})

# Targets that wrap a multi-command CLI where the first arg after `--`
# identifies the subcommand.
_SUBCOMMAND_TARGETS = frozenset({"@rules_dart//dart"})

SPECS = (
    {
        "doc": "rules_flutter/docs/cli-parity.md",
        "runs": {
            "bazel test //...": (
                "e2e",
                "rules_flutter/e2e/hello_world/e2e.yaml",
            ),
            "bazel build -c dbg //:app_linux": (
                "e2e",
                "rules_flutter/e2e/stock_dev_loop/e2e.yaml",
            ),
            "bazel run @rules_flutter//flutter:pub -- add <pkg>": (
                "e2e",
                "rules_flutter/e2e/pub_first_lock/e2e.yaml",
            ),
            "bazel run //:gazelle": (
                "e2e",
                "rules_flutter/e2e/gazelle/e2e.yaml",
            ),
            "bazel run //:apple_pin": (
                "e2e",
                "rules_flutter/e2e/apple_pin/e2e.yaml",
            ),
            "bazel run //:swiftpm_pin": (
                "e2e",
                "rules_flutter/e2e/ios_spm_model/e2e.yaml",
            ),
        },
        "not_run": {
            "bazel run //:android_pin": (
                "strict target //:android_pin is not in any e2e.yaml run: entry or "
                "repo CI workflow (e2e/android_model_red runs //initscripts:android_pin "
                "expecting failure; e2e/android_example/.github/workflows/refresh-android-pin.yml "
                "is an example workflow not run by repo CI); requires host stock "
                "`flutter pub get`, Android SDK, and Gradle"
            ),
            "bazel run @rules_flutter//tools/flutter_dev -- run --machine --bazel-target=//:app -d <device>": (
                "requires a connected device/display and matching stock `flutter`; "
                "flutter-full.yaml builds //tools/flutter_dev:flutter_dev and runs the "
                "built binary via agent_e2e under xvfb-run, but no e2e.yaml or workflow "
                "invokes `bazel run @rules_flutter//tools/flutter_dev -- run --machine ...`"
            ),
        },
    },
    {
        "doc": "rules_dart/docs/cli-parity.md",
        "runs": {
            "bazel test //...": (
                "e2e",
                "rules_dart/e2e/hello_world/e2e.yaml",
            ),
            "bazel run //:gazelle": (
                "e2e",
                "rules_dart/e2e/gazelle/e2e.yaml",
            ),
            "bazel build //...": (
                "e2e",
                "rules_dart/e2e/hello_world/e2e.yaml",
            ),
            "bazel run //:app [-- <args>]": (
                "e2e",
                "rules_dart/e2e/other_sdk/e2e.yaml",
            ),
            "bazel run //:fix": (
                "e2e",
                "rules_dart/e2e/fix/e2e.yaml",
                {"target_in_workspace": "//dirty:fix"},
            ),
            "bazel run //:format -- lib test": (
                "e2e",
                "rules_dart/e2e/sdk_coupling/e2e.yaml",
            ),
        },
        "not_run": {
            "bazel run @rules_dart//dart -- pub add <pkg>": (
                "no e2e.yaml or workflow runs `@rules_dart//dart -- pub ...` "
                "(e2e/pub_first_lock and e2e/pub_workspace only match it in error messages; "
                "e2e/ide runs `-- analyze` and dart scripts); resolving packages online "
                "mutates pubspec.yaml/pubspec.lock"
            ),
            "bazel run @rules_dart//dart -- pub publish --dry-run": (
                "no e2e.yaml or workflow runs `@rules_dart//dart -- pub publish`; "
                "checks a real package directory and pub.dev rules"
            ),
        },
    },
)


def _read(relpath):
    with open(os.path.join(ROOT, relpath), encoding="utf-8") as fh:
        return fh.read()


def _agent_block(markdown):
    lines = markdown.splitlines()
    start = next(
        (i for i, line in enumerate(lines) if line.strip() == "## For coding agents"),
        None,
    )
    if start is None:
        raise AssertionError("Heading not found: ## For coding agents")
    in_fence = False
    block_lines = []
    for line in lines[start + 1 :]:
        if line.startswith("```"):
            if in_fence:
                return "\n".join(block_lines)
            in_fence = True
            continue
        if in_fence:
            block_lines.append(line)
        elif re.match(r"^#{1,2}\s+", line):
            break
    raise AssertionError("Fenced block not found under ## For coding agents")


def _extract_bazel_commands(block):
    commands = []
    for span in re.findall(r"`([^`]+)`", block):
        cmd = " ".join(span.split())
        if cmd.startswith("bazel ") and len(cmd.split()) > 2:
            if cmd not in commands:
                commands.append(cmd)
    return commands


def _extract_e2e_commands(yaml_text):
    commands = []
    for line in yaml_text.splitlines():
        m = re.match(r"^\s*run:\s*(.+?)\s*$", line)
        if m:
            cmd = m.group(1).strip().strip('"').strip("'")
            if cmd.startswith("bazel "):
                commands.append(cmd)
    return commands


def _extract_workflow_step_commands(yaml_text, step_name):
    lines = yaml_text.splitlines()
    for i, line in enumerate(lines):
        m = re.match(r"^(\s*)-\s*name:\s*(.+?)\s*$", line)
        if not m:
            continue
        name = m.group(2).strip().strip('"').strip("'")
        if name != step_name:
            continue
        indent = len(m.group(1))
        step_lines = []
        for nxt in lines[i + 1 :]:
            nxt_m = re.match(r"^(\s*)-\s*name:\s*", nxt)
            if nxt_m and len(nxt_m.group(1)) <= indent:
                break
            if nxt.strip() and not nxt.startswith(" " * (indent + 1)):
                break
            step_lines.append(nxt)
        commands = []
        for sl in step_lines:
            rm = re.search(r"\b(bazel\s+.+)$", sl)
            if rm:
                commands.append(rm.group(1).strip())
        return commands
    raise AssertionError(f"workflow step not found: {step_name!r}")


def _is_placeholder(token):
    return bool(re.fullmatch(r"<[^>]+>", token))


def _parse_bazel(cmd):
    cleaned = re.sub(r"\s*\[--[^\]]*\]\s*$", "", cmd.strip())
    tokens = cleaned.split()
    if len(tokens) < 3 or tokens[0] != "bazel":
        return None
    if "--" in tokens:
        sep = tokens.index("--")
        head, after = tokens[1:sep], tokens[sep + 1 :]
    else:
        head, after = tokens[1:], []
    verb = head[0]
    target = None
    i = 1
    while i < len(head):
        tok = head[i]
        if tok in _VALUE_FLAGS:
            i += 2
            continue
        if tok.startswith("-"):
            i += 1
            continue
        target = tok
        break
    if target is None:
        return None
    return (verb, target, tuple(after))


def _matches(doc_cmd, ci_cmd, target_in_workspace=None):
    doc_parsed = _parse_bazel(doc_cmd)
    ci_parsed = _parse_bazel(ci_cmd)
    if doc_parsed is None or ci_parsed is None:
        return False
    doc_verb, doc_target, doc_after = doc_parsed
    ci_verb, ci_target, ci_after = ci_parsed
    expected_target = (
        target_in_workspace if target_in_workspace is not None else doc_target
    )
    if doc_verb != ci_verb or expected_target != ci_target:
        return False
    if doc_target in _SUBCOMMAND_TARGETS and doc_after:
        if not ci_after:
            return False
        if not _is_placeholder(doc_after[0]) and doc_after[0] != ci_after[0]:
            return False
    return True


class CliParityAgentBlockTest(unittest.TestCase):
    def test_agent_block_commands_match_ci_or_are_explicitly_not_run(self):
        for spec in SPECS:
            with self.subTest(doc=spec["doc"]):
                doc_commands = _extract_bazel_commands(
                    _agent_block(_read(spec["doc"]))
                )
                self.assertTrue(
                    doc_commands,
                    f"no bazel commands found in {spec['doc']}",
                )
                runs = spec["runs"]
                not_run = spec["not_run"]

                overlap = sorted(set(runs) & set(not_run))
                self.assertEqual(
                    overlap,
                    [],
                    f"{spec['doc']}: commands listed in both runs and not_run: {overlap}",
                )

                for cmd in runs:
                    self.assertIn(
                        cmd,
                        doc_commands,
                        f"stale runs entry {cmd!r} not in {spec['doc']}",
                    )
                for cmd, reason in not_run.items():
                    self.assertTrue(
                        reason.strip(),
                        f"empty reason for NOT_RUN command {cmd!r} in {spec['doc']}",
                    )
                    self.assertIn(
                        cmd,
                        doc_commands,
                        f"stale NOT_RUN entry {cmd!r} not in {spec['doc']}",
                    )

                uncovered = [
                    cmd for cmd in doc_commands if cmd not in runs and cmd not in not_run
                ]
                self.assertEqual(
                    uncovered,
                    [],
                    f"{spec['doc']}: commands neither mapped to CI nor listed in "
                    f"NOT_RUN: {uncovered}",
                )

                for cmd, ref in runs.items():
                    kind = ref[0]
                    target_in_workspace = None
                    if kind == "e2e":
                        relpath = ref[1]
                        if len(ref) == 3:
                            opts = ref[2]
                            self.assertIsInstance(
                                opts,
                                dict,
                                f"expected dict options for {cmd!r}, got {opts!r}",
                            )
                            self.assertEqual(
                                set(opts) - {"target_in_workspace"},
                                set(),
                                f"unknown options for {cmd!r}: {sorted(opts)}",
                            )
                            target_in_workspace = opts.get("target_in_workspace")
                            if target_in_workspace is not None:
                                doc_parsed = _parse_bazel(cmd)
                                self.assertIsNotNone(
                                    doc_parsed,
                                    f"could not parse doc command {cmd!r}",
                                )
                                self.assertTrue(
                                    doc_parsed[1].startswith("//:"),
                                    f"target_in_workspace only allowed for root-package "
                                    f"targets (//:<name>), got {doc_parsed[1]!r} in {cmd!r}",
                                )
                                self.assertTrue(
                                    isinstance(target_in_workspace, str)
                                    and target_in_workspace.startswith("//"),
                                    f"invalid target_in_workspace for {cmd!r}: "
                                    f"{target_in_workspace!r}",
                                )
                        elif len(ref) != 2:
                            self.fail(f"invalid e2e mapping for {cmd!r}: {ref!r}")
                        ci_cmds = _extract_e2e_commands(_read(relpath))
                        source = relpath
                    elif kind == "workflow":
                        relpath, step_name = ref[1], ref[2]
                        ci_cmds = _extract_workflow_step_commands(
                            _read(relpath), step_name
                        )
                        source = f"{relpath} ({step_name!r})"
                    else:
                        self.fail(f"unknown mapping kind {kind!r} for {cmd!r}")

                    self.assertTrue(
                        any(
                            _matches(
                                cmd,
                                ci_cmd,
                                target_in_workspace=target_in_workspace,
                            )
                            for ci_cmd in ci_cmds
                        ),
                        f"{spec['doc']}: {cmd!r} not matched by any run command in "
                        f"{source} (found: {ci_cmds})",
                    )


if __name__ == "__main__":
    unittest.main()
