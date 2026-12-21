#!/usr/bin/env python3
"""Unit tests for docs/snippet_check.py.

Covers valid repository checks, workspace extraction, bad markers, unclosed/malformed
fenced blocks, snippet drift/syntax failures, and Markdown link/anchor consistency.

Run from the repository root:
    python3 -I docs/snippet_check_test.py
"""

from __future__ import annotations

import os
import pathlib
import re
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import snippet_check as sc  # noqa: E402


class SnippetExtractorAndCheckerTest(unittest.TestCase):
    """Tests marker extraction, syntax/drift validation, anchor checks, and extraction."""

    def _copy_repo_inputs(self, dest: pathlib.Path) -> None:
        """Copies the files snippet_check reads from the real repo into a temp root."""
        paths = list(sc.DOCUMENTED_FILES) + [
            "rules_dart/.bazelversion",
            "rules_dart/MODULE.bazel",
            "rules_dart/dart/BUILD.bazel",
            "rules_dart/dart/defs.bzl",
            "rules_dart/dart/extensions.bzl",
            "rules_dart/dart/private/versions.bzl",
            "rules_dart/dart/pub/extensions.bzl",
            "rules_flutter/.bazelversion",
            "rules_flutter/MODULE.bazel",
            "rules_flutter/flutter/BUILD.bazel",
            "rules_flutter/flutter/defs.bzl",
            "rules_flutter/flutter/extensions.bzl",
            "rules_flutter/flutter/private/versions.bzl",
            "rules_flutter/tools/flutter_dev/README.md",
        ]
        for sub in ("rules_dart/docs", "rules_flutter/docs"):
            for md in (sc.ROOT / sub).glob("*.md"):
                paths.append(str(md.relative_to(sc.ROOT)))
        for module_file in sorted((sc.ROOT / "examples").glob("*/MODULE.bazel")):
            paths.append(str(module_file.relative_to(sc.ROOT)))
        for rel in sorted(set(paths)):
            src = sc.ROOT / rel
            if not src.is_file():
                continue
            target = dest / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, target)

    def _with_temp_repo(self, edits: dict[str, str]) -> list[str]:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            self._copy_repo_inputs(tmp)
            for rel, content in edits.items():
                target = tmp / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(content, encoding="utf-8")
            return sc.check_repo(tmp)

    def test_real_repo_passes(self) -> None:
        errors = sc.check_repo(sc.ROOT)
        self.assertEqual([], errors, "\n".join(errors))

    def test_extract_workspaces(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            dart_out = tmp / "dart_ws"
            dart_files = sc.assemble_workspace("rules_dart/README.md", dart_out, local_checkout=True)
            self.assertIn("MODULE.bazel", dart_files)
            self.assertIn("BUILD.bazel", dart_files)
            self.assertIn("pubspec.yaml", dart_files)
            self.assertIn("lib/greeting.dart", dart_files)
            self.assertIn("test/greeting_test.dart", dart_files)
            self.assertEqual("9.3.0", (dart_out / ".bazelversion").read_text(encoding="utf-8").strip())
            mod_text = (dart_out / "MODULE.bazel").read_text(encoding="utf-8")
            self.assertIn("local_path_override(", mod_text)
            self.assertIn("pub.from_lock(", mod_text)
            self.assertNotIn("archive_override(", mod_text)

            flutter_out = tmp / "flutter_ws"
            flutter_files = sc.assemble_workspace("rules_flutter/README.md", flutter_out, local_checkout=True)
            self.assertIn("lib/main.dart", flutter_files)
            self.assertIn("test/widget_test.dart", flutter_files)
            self.assertIn("flutter.pub(", (flutter_out / "MODULE.bazel").read_text(encoding="utf-8"))

            mig_out = tmp / "mig_ws"
            mig_files = sc.assemble_workspace("rules_flutter/docs/migrating.md", mig_out, local_checkout=True)
            self.assertIn(".bazelrc", mig_files)
            self.assertIn(".gitignore", mig_files)
            self.assertIn("analysis_options.yaml", mig_files)
            self.assertEqual("9.3.0", (mig_out / ".bazelversion").read_text(encoding="utf-8").strip())

    # --- Bad markers ---------------------------------------------------------

    def test_bad_marker_empty_id(self) -> None:
        _, errors = sc.extract_blocks("<!-- block: -->\n```text\n9.3.0\n```\n", "doc.md")
        self.assertTrue(any("malformed block marker" in e for e in errors), errors)

    def test_bad_marker_invalid_chars(self) -> None:
        _, errors = sc.extract_blocks("<!-- block: Bad_Id! -->\n```text\n9.3.0\n```\n", "doc.md")
        self.assertTrue(any("malformed block marker" in e for e in errors), errors)

    def test_bad_marker_unclosed_comment(self) -> None:
        _, errors = sc.extract_blocks("<!-- block: start-bazelversion\n```text\n9.3.0\n```\n", "doc.md")
        self.assertTrue(any("malformed block marker" in e for e in errors), errors)

    def test_duplicate_block_id(self) -> None:
        text = (
            "<!-- block: start-a -->\n```text\n1\n```\n"
            "<!-- block: start-a -->\n```text\n2\n```\n"
        )
        _, errors = sc.extract_blocks(text, "doc.md")
        self.assertTrue(any("duplicate block id 'start-a'" in e for e in errors), errors)

    def test_missing_and_unexpected_expected_blocks(self) -> None:
        original = (sc.ROOT / "rules_dart/README.md").read_text(encoding="utf-8")
        mutated = original.replace("<!-- block: start-test -->", "<!-- block: start-extra -->")
        errors = self._with_temp_repo({"rules_dart/README.md": mutated})
        self.assertTrue(any("missing expected block '<!-- block: start-test -->'" in e for e in errors), errors)
        self.assertTrue(any("unexpected block id 'start-extra'" in e for e in errors), errors)

    # --- Unclosed / malformed blocks ----------------------------------------

    def test_unclosed_code_fence_after_marker(self) -> None:
        text = "<!-- block: start-a -->\n```starlark\nname = 'x'\n"
        _, errors = sc.extract_blocks(text, "doc.md")
        self.assertTrue(any("unclosed code fence for block 'start-a'" in e for e in errors), errors)

    def test_marker_at_eof_without_fence(self) -> None:
        _, errors = sc.extract_blocks("<!-- block: start-a -->\n", "doc.md")
        self.assertTrue(any("has no following code fence" in e for e in errors), errors)

    def test_marker_followed_by_prose(self) -> None:
        _, errors = sc.extract_blocks("<!-- block: start-a -->\nNot a fence.\n", "doc.md")
        self.assertTrue(any("must be followed by a fenced code block" in e for e in errors), errors)

    def test_missing_fence_language(self) -> None:
        _, errors = sc.extract_blocks("<!-- block: start-a -->\n```\n9.3.0\n```\n", "doc.md")
        self.assertTrue(any("missing a fence language tag" in e for e in errors), errors)

    def test_empty_block_content(self) -> None:
        _, errors = sc.extract_blocks("<!-- block: start-a -->\n```text\n   \n```\n", "doc.md")
        self.assertTrue(any("has empty content" in e for e in errors), errors)

    def test_wrong_fence_language_for_expected_block(self) -> None:
        original = (sc.ROOT / "rules_dart/README.md").read_text(encoding="utf-8")
        mutated = original.replace("<!-- block: start-build -->\n\n```starlark", "<!-- block: start-build -->\n\n```python", 1)
        errors = self._with_temp_repo({"rules_dart/README.md": mutated})
        self.assertTrue(any("has language 'python', expected 'starlark'" in e for e in errors), errors)

    # --- Snippet drift / syntax failures ------------------------------------

    def test_bazelversion_comment_or_drift_fails(self) -> None:
        original = (sc.ROOT / "rules_flutter/docs/migrating.md").read_text(encoding="utf-8")
        with_comment = original.replace("<!-- block: step-1-bazelversion -->\n\n```text\n9.3.0", "<!-- block: step-1-bazelversion -->\n\n```text\n# .bazelversion\n9.3.0", 1)
        errors = self._with_temp_repo({"rules_flutter/docs/migrating.md": with_comment})
        self.assertTrue(any("must not contain '#' comment lines" in e for e in errors), errors)

        drifted = original.replace("<!-- block: step-1-bazelversion -->\n\n```text\n9.3.0", "<!-- block: step-1-bazelversion -->\n\n```text\n8.0.0", 1)
        errors2 = self._with_temp_repo({"rules_flutter/docs/migrating.md": drifted})
        self.assertTrue(any("!= rules_flutter/.bazelversion" in e for e in errors2), errors2)

    def test_starlark_syntax_and_python_only_constructs_fail(self) -> None:
        original = (sc.ROOT / "rules_dart/README.md").read_text(encoding="utf-8")
        bad_syntax = original.replace('name = "my_app"', 'name = "my_app', 1)
        errors = self._with_temp_repo({"rules_dart/README.md": bad_syntax})
        self.assertTrue(any("Starlark syntax error" in e for e in errors), errors)

        py_only = original.replace('dart_test(', 'class NotStarlark:\n    pass\ndart_test(', 1)
        errors2 = self._with_temp_repo({"rules_dart/README.md": py_only})
        self.assertTrue(any("not valid Starlark" in e for e in errors2), errors2)

    def test_load_missing_symbol_or_file_fails(self) -> None:
        original = (sc.ROOT / "rules_flutter/README.md").read_text(encoding="utf-8")
        bad_sym = original.replace('"flutter_library"', '"flutter_nonexistent"', 1)
        errors = self._with_temp_repo({"rules_flutter/README.md": bad_sym})
        self.assertTrue(any("unknown symbol 'flutter_nonexistent'" in e for e in errors), errors)

        bad_file = original.replace("@rules_flutter//flutter:defs.bzl", "@rules_flutter//flutter:missing.bzl", 1)
        errors2 = self._with_temp_repo({"rules_flutter/README.md": bad_file})
        self.assertTrue(any("missing file rules_flutter/flutter/missing.bzl" in e for e in errors2), errors2)

    def test_unknown_sdk_version_fails(self) -> None:
        dart_readme = (sc.ROOT / "rules_dart/README.md").read_text(encoding="utf-8")
        bad_dart = dart_readme.replace('dart_version = "3.14.2"', 'dart_version = "3.99.9"', 1)
        errors = self._with_temp_repo({"rules_dart/README.md": bad_dart})
        self.assertTrue(any("dart_version '3.99.9' is not in rules_dart TOOL_VERSIONS" in e for e in errors), errors)

        flutter_readme = (sc.ROOT / "rules_flutter/README.md").read_text(encoding="utf-8")
        bad_flutter = re.sub(r'flutter_version = "[^"]+"', 'flutter_version = "3.99.9"', flutter_readme, count=1)
        self.assertNotEqual(bad_flutter, flutter_readme)
        errors2 = self._with_temp_repo({"rules_flutter/README.md": bad_flutter})
        self.assertTrue(any("flutter_version '3.99.9' is not in rules_flutter FLUTTER_VERSIONS" in e for e in errors2), errors2)

    def test_shell_syntax_and_target_drift_fail(self) -> None:
        original = (sc.ROOT / "rules_dart/README.md").read_text(encoding="utf-8")
        bad_sh = original.replace("touch BUILD.bazel && bazel run @rules_dart//dart -- pub get", "if [ -f x; then echo", 1)
        errors = self._with_temp_repo({"rules_dart/README.md": bad_sh})
        self.assertTrue(any("shell syntax error" in e for e in errors), errors)

        bad_target = original.replace("@rules_dart//dart -- pub get", "@rules_dart//dart:nonexistent_tool -- pub get", 1)
        errors2 = self._with_temp_repo({"rules_dart/README.md": bad_target})
        self.assertTrue(any("unknown target 'nonexistent_tool'" in e for e in errors2), errors2)

    def test_module_pub_append_drift_fails(self) -> None:
        original = (sc.ROOT / "rules_flutter/README.md").read_text(encoding="utf-8")
        bad_append = original.replace('flutter.pub(name = "deps", lock = "//:pubspec.lock")', 'flutter.pub(name = "deps", lock =', 1)
        errors = self._with_temp_repo({"rules_flutter/README.md": bad_append})
        self.assertTrue(any("Starlark syntax error" in e for e in errors), errors)

        unrecognized = original.replace("cat <<'EOF' >> MODULE.bazel\nflutter.pub(name = \"deps\", lock = \"//:pubspec.lock\")\nuse_repo(flutter, \"deps\")\nEOF", "echo 'bad' > other.txt", 1)
        errors2 = self._with_temp_repo({"rules_flutter/README.md": unrecognized})
        self.assertTrue(any("must append to MODULE.bazel" in e for e in errors2), errors2)

    def test_archive_override_versions_match_bazel_dep(self) -> None:
        matching = (
            "<!-- block: mod -->\n```starlark\n"
            'bazel_dep(name = "ai_rules_dart", version = "1.2.3", repo_name = "rules_dart")\n'
            'archive_override(module_name = "ai_rules_dart", strip_prefix = "rules_dart-1.2.3", '
            'integrity = "sha256-x", '
            'urls = ["https://example/rules_dart-v1.2.3/rules_dart-v1.2.3.tar.gz"])\n'
            "```\n"
        )
        blocks, errors = sc.extract_blocks(matching, "doc.md")
        self.assertEqual([], errors)
        self.assertEqual([], sc._validate_doc_blocks("doc.md", blocks, sc.ROOT))

        mismatching = (
            "<!-- block: mod-bad -->\n```starlark\n"
            'bazel_dep(name = "ai_rules_dart", version = "1.2.3", repo_name = "rules_dart")\n'
            'archive_override(module_name = "ai_rules_dart", strip_prefix = "rules_dart-1.2.4", '
            'integrity = "sha256-x", '
            'urls = ["https://example/rules_dart-v1.2.3/rules_dart-v1.2.5.tar.gz"])\n'
            "```\n"
        )
        blocks, errors = sc.extract_blocks(mismatching, "doc.md")
        self.assertEqual([], errors)
        mismatch_errors = sc._validate_doc_blocks("doc.md", blocks, sc.ROOT)
        self.assertEqual(2, len(mismatch_errors), mismatch_errors)
        self.assertTrue(
            any("doc.md" in e and "mod-bad" in e and "1.2.3" in e and "1.2.4" in e for e in mismatch_errors),
            mismatch_errors,
        )
        self.assertTrue(
            any("doc.md" in e and "mod-bad" in e and "1.2.3" in e and "1.2.5" in e for e in mismatch_errors),
            mismatch_errors,
        )

    def test_example_module_overrides_match_bazel_dep(self) -> None:
        example = (sc.ROOT / "examples/flutter_app/MODULE.bazel").read_text(encoding="utf-8")
        version = re.search(r'bazel_dep\(name = "ai_rules_flutter", version = "([^"]+)"', example).group(1)
        other = "1.2.0" if version != "1.2.0" else "1.2.1"
        bad = example.replace(
            f'strip_prefix = "rules_flutter-{version}"', f'strip_prefix = "rules_flutter-{other}"', 1
        )
        self.assertNotEqual(bad, example)
        errors = self._with_temp_repo({"examples/flutter_app/MODULE.bazel": bad})
        self.assertTrue(
            any(
                "examples/flutter_app/MODULE.bazel" in e
                and "ai_rules_flutter" in e
                and version in e
                and other in e
                for e in errors
            ),
            errors,
        )

    def test_local_checkout_rewrite_uses_posix_paths(self) -> None:
        mod = 'bazel_dep(name = "ai_rules_flutter", version = "<version>")\narchive_override(module_name = "ai_rules_flutter", urls = ["https://x"])\n'
        out = sc._rewrite_for_local_checkout(mod, sc.ROOT, "rules_flutter/docs/migrating.md")
        self.assertIn('local_path_override(', out)
        self.assertIn('/rules_flutter"', out)
        self.assertIn('/rules_dart"', out)
        self.assertNotIn("\\", out)

    def test_local_checkout_rewrite_replaces_the_dart_version_placeholder(self) -> None:
        mod = (
            'bazel_dep(name = "ai_rules_flutter", version = "<version>")\\n'
            'bazel_dep(name = "ai_rules_dart", version = "<dart-version>")\\n'
        )
        out = sc._rewrite_for_local_checkout(mod, sc.ROOT, "rules_flutter/docs/migrating.md")
        self.assertNotIn("<version>", out)
        self.assertNotIn("<dart-version>", out)
        self.assertEqual(2, out.count('version = "0.0.0"'))

    def test_yaml_and_bazelrc_and_dart_and_gitignore_failures(self) -> None:
        mig = (sc.ROOT / "rules_flutter/docs/migrating.md").read_text(encoding="utf-8")
        bad_yaml = mig.replace('    - "bazel-*/**"', '\t- "bazel-*/**"', 1)
        errors = self._with_temp_repo({"rules_flutter/docs/migrating.md": bad_yaml})
        self.assertTrue(any("must not contain literal tabs" in e for e in errors), errors)

        bad_rc = mig.replace("startup --windows_enable_symlinks", "bogus_cmd --foo", 1)
        errors2 = self._with_temp_repo({"rules_flutter/docs/migrating.md": bad_rc})
        self.assertTrue(any("invalid bazelrc directive" in e for e in errors2), errors2)

        no_symlinks_rc = mig.replace("startup --windows_enable_symlinks", "common --nobuild_runfile_links", 1)
        errors_sym = self._with_temp_repo({"rules_flutter/docs/migrating.md": no_symlinks_rc})
        self.assertTrue(any("must enable --windows_enable_symlinks" in e for e in errors_sym), errors_sym)

        old_jdk_rc = mig.replace(
            "startup --windows_enable_symlinks",
            "startup --windows_enable_symlinks\ncommon --tool_java_language_version=11",
            1,
        )
        errors_jdk = self._with_temp_repo({"rules_flutter/docs/migrating.md": old_jdk_rc})
        self.assertTrue(any("below 17" in e for e in errors_jdk), errors_jdk)

        bad_gi = mig.replace("/bazel-*", "/other-*", 1)
        errors3 = self._with_temp_repo({"rules_flutter/docs/migrating.md": bad_gi})
        self.assertTrue(any("must ignore '/bazel-*'" in e for e in errors3), errors3)

        bad_step4 = mig.replace("bazel test //:widget_test", "bazel test //:wrong_target", 1)
        errors4 = self._with_temp_repo({"rules_flutter/docs/migrating.md": bad_step4})
        self.assertTrue(any("'step-4-test' target does not match" in e for e in errors4), errors4)

        dart_readme = (sc.ROOT / "rules_dart/README.md").read_text(encoding="utf-8")
        bad_dart = dart_readme.replace("expect(greet('Bazel'), 'Hello, Bazel!')", "expect(greet('Bazel', 'Hello, Bazel!'", 1)
        errors5 = self._with_temp_repo({"rules_dart/README.md": bad_dart})
        self.assertTrue(any("unclosed '('" in e for e in errors5), errors5)

    def test_broken_markdown_link_and_anchor_fail(self) -> None:
        mig = (sc.ROOT / "rules_flutter/docs/migrating.md").read_text(encoding="utf-8")
        bad_link = mig.replace("[side-by-side.md](side-by-side.md)", "[side-by-side.md](missing-doc.md)", 1)
        errors = self._with_temp_repo({"rules_flutter/docs/migrating.md": bad_link})
        self.assertTrue(any("broken relative link 'missing-doc.md'" in e for e in errors), errors)

        bad_anchor = mig.replace("../README.md#modulebazel", "../README.md#nonexistent-heading", 1)
        errors2 = self._with_temp_repo({"rules_flutter/docs/migrating.md": bad_anchor})
        self.assertTrue(any("missing markdown anchor '../README.md#nonexistent-heading'" in e for e in errors2), errors2)

        dart_readme = (sc.ROOT / "rules_dart/README.md").read_text(encoding="utf-8")
        bad_backticked_link = dart_readme.replace("[`docs/pub.md`](docs/pub.md)", "[`docs/missing.md`](docs/missing.md)", 1)
        errors3 = self._with_temp_repo({"rules_dart/README.md": bad_backticked_link})
        self.assertTrue(any("broken relative link 'docs/missing.md'" in e for e in errors3), errors3)


if __name__ == "__main__":
    result = unittest.main(argv=[sys.argv[0], "-v"], exit=False).result
    sys.exit(0 if result.wasSuccessful() else 1)
