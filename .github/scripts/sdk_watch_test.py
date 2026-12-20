#!/usr/bin/env python3
"""Offline unit tests for .github/scripts/sdk_watch.py."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sdk_watch  # noqa: E402


def _write_fake_repo(root: Path, flutter_versions: list[str], dart_versions: list[str]) -> None:
    flutter_bzl = root / "rules_flutter/flutter/private/versions.bzl"
    flutter_bzl.parent.mkdir(parents=True, exist_ok=True)
    f_entries = "\n".join(f'    "{v}": struct(engine_revision="abc"),' for v in flutter_versions)
    flutter_bzl.write_text(f"FLUTTER_VERSIONS = {{\n{f_entries}\n}}\nARTIFACT_CHECKSUMS = {{}}\n", encoding="utf-8")

    dart_bzl = root / "rules_dart/dart/private/versions.bzl"
    dart_bzl.parent.mkdir(parents=True, exist_ok=True)
    d_entries = "\n".join(f'    "{v}": {{"linux-x64": "00"}},' for v in dart_versions)
    dart_bzl.write_text(f"TOOL_VERSIONS = {{\n{d_entries}\n}}\nCROSS = {{}}\n", encoding="utf-8")


def _flutter_feed(releases: list[dict], current_beta: str = "") -> dict:
    return {
        "current_release": {"beta": current_beta, "stable": releases[0]["hash"] if releases else ""},
        "releases": releases,
    }


class SdkWatchTests(unittest.TestCase):
    def test_new_patch_and_new_line_and_dart(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fake_repo(root, ["3.50.3", "3.47.9", "3.44.8"], ["3.14.4", "3.13.7", "3.12.2"])
            flutter_json = _flutter_feed([
                {"hash": "h1", "channel": "stable", "version": "3.50.4", "dart_sdk_version": "3.14.4", "release_date": "2026-12-19T10:00:00Z"},
                {"hash": "h2", "channel": "stable", "version": "3.51.0", "dart_sdk_version": "3.15.0 (build)", "release_date": "2026-12-19T11:00:00Z"},
                {"hash": "h3", "channel": "stable", "version": "3.47.9", "dart_sdk_version": "3.13.7", "release_date": "2026-12-01T00:00:00Z"},
            ])
            dart_stable = {"version": "3.15.0", "date": "2026-12-19"}
            missing, _, _, _, _ = sdk_watch.run_watch(
                repo_root=root,
                flutter_json=flutter_json,
                dart_stable_json=dart_stable,
                dart_beta_json=None,
                create_issues_flag=False,
                gh_repo=None,
            )
            self.assertEqual([("flutter", "3.50.4", "new_patch"), ("flutter", "3.51.0", "new_line"), ("dart", "3.15.0", "new_line")], [(m.sdk, m.version, m.kind) for m in missing])
            body = sdk_watch.issue_body(missing[0])
            self.assertIn("ASSETS_TOOL_API=api_3_50", body)
            self.assertIn("bazel run //tools/update_flutter_version -- 3.50.4", body)
            self.assertIn("update_cross_sdk_versions -- 3.14.4", body)
            new_line_body = sdk_watch.issue_body(missing[1])
            self.assertIn("ASSETS_TOOL_API=<assets_tool_api>", new_line_body)
            self.assertIn("flutter/private/sdk_lines.bzl", new_line_body)
            self.assertNotIn("api_3_51", new_line_body)

    def test_nothing_new_and_historical_ignored(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fake_repo(root, ["3.50.3", "3.47.9", "3.44.8"], ["3.14.4"])
            flutter_json = _flutter_feed([
                {"hash": "h1", "channel": "stable", "version": "3.50.3", "dart_sdk_version": "3.14.3", "release_date": "2026-12-10T00:00:00Z"},
                {"hash": "h2", "channel": "stable", "version": "3.41.5", "dart_sdk_version": "3.11.0", "release_date": "2026-08-01T00:00:00Z"},
            ])
            missing, _, _, _, summary = sdk_watch.run_watch(
                repo_root=root,
                flutter_json=flutter_json,
                dart_stable_json={"version": "3.14.4", "date": "2026-12-15"},
                dart_beta_json=None,
                create_issues_flag=False,
                gh_repo=None,
            )
            self.assertEqual([], missing)
            self.assertIn("No new stable Flutter or Dart releases", summary)

    def test_held_line_3_44_skipped(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fake_repo(root, ["3.50.3", "3.44.8"], ["3.14.4"])
            flutter_json = _flutter_feed([
                {"hash": "h1", "channel": "stable", "version": "3.50.3", "dart_sdk_version": "3.14.3", "release_date": "2026-12-10T00:00:00Z"},
                {"hash": "h2", "channel": "stable", "version": "3.44.9", "dart_sdk_version": "3.12.3", "release_date": "2026-12-11T00:00:00Z"},
            ])
            missing, _, _, _, _ = sdk_watch.run_watch(
                repo_root=root,
                flutter_json=flutter_json,
                dart_stable_json={"version": "3.14.4", "date": "2026-12-15"},
                dart_beta_json=None,
                create_issues_flag=False,
                gh_repo=None,
            )
            self.assertEqual([], missing)

    def test_multiple_patches_only_newest_opens_issue(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fake_repo(root, ["3.50.3"], ["3.14.4"])
            flutter_json = _flutter_feed([
                {"hash": "h1", "channel": "stable", "version": "3.50.4", "dart_sdk_version": "3.14.4", "release_date": "2026-12-17T00:00:00Z"},
                {"hash": "h2", "channel": "stable", "version": "3.50.5", "dart_sdk_version": "3.14.4", "release_date": "2026-12-19T00:00:00Z"},
            ])
            missing, _, _, _, _ = sdk_watch.run_watch(
                repo_root=root,
                flutter_json=flutter_json,
                dart_stable_json={"version": "3.14.4", "date": "2026-12-15"},
                dart_beta_json=None,
                create_issues_flag=False,
                gh_repo=None,
            )
            self.assertEqual([("flutter", "3.50.5")], [(m.sdk, m.version) for m in missing])

    def test_retracted_release_ignored(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fake_repo(root, ["3.50.3"], ["3.14.4"])
            flutter_json = _flutter_feed([
                {"hash": "h2", "channel": "stable", "version": "3.50.4", "retracted": True, "release_date": "2026-12-19T00:00:00Z"},
                {"hash": "h1", "channel": "stable", "version": "3.50.3", "release_date": "2026-12-10T00:00:00Z"},
            ])
            missing, _, _, _, _ = sdk_watch.run_watch(
                repo_root=root,
                flutter_json=flutter_json,
                dart_stable_json={"version": "3.14.4", "date": "2026-12-15"},
                dart_beta_json=None,
                create_issues_flag=False,
                gh_repo=None,
            )
            self.assertEqual([], missing)

    def test_beta_written_to_summary_only_never_opens_issue(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fake_repo(root, ["3.50.3"], ["3.14.4"])
            flutter_json = _flutter_feed(
                [
                    {"hash": "h1", "channel": "stable", "version": "3.50.3", "release_date": "2026-12-10T00:00:00Z"},
                    {"hash": "hb", "channel": "beta", "version": "3.51.0-0.1.pre", "release_date": "2026-12-18T00:00:00Z"},
                ],
                current_beta="hb",
            )
            missing, betas, created, _, summary = sdk_watch.run_watch(
                repo_root=root,
                flutter_json=flutter_json,
                dart_stable_json={"version": "3.14.4", "date": "2026-12-15"},
                dart_beta_json={"version": "3.15.0-100.0.beta", "date": "2026-12-18"},
                create_issues_flag=True,
                gh_repo="SimpleSoftwareOrg/ai_rules_dart",
            )
            self.assertEqual([], missing)
            self.assertEqual([], created)
            self.assertEqual("3.51.0-0.1.pre", betas[0].version)
            self.assertEqual("3.15.0-100.0.beta", betas[1].version)
            self.assertIn("3.51.0-0.1.pre", summary)
            self.assertIn("3.15.0-100.0.beta", summary)

    def test_bad_or_injection_version_rejected(self) -> None:
        self.assertIsNone(sdk_watch.parse_strict_version("3.50.4; rm -rf /"))
        self.assertIsNone(sdk_watch.parse_strict_version("3.50.4\n# injected"))
        self.assertIsNone(sdk_watch.parse_strict_version("3.50.4-dev.1"))
        with self.assertRaises(ValueError):
            sdk_watch.parse_dart_stable_feed({"version": "3.15.0; whoami", "date": "2026-12-19"})
        with self.assertRaises(ValueError):
            sdk_watch.parse_flutter_feed({
                "current_release": {"stable": "hbad"},
                "releases": [{"hash": "hbad", "channel": "stable", "version": "3.50.4$(id)"}],
            })
        bad_cand = sdk_watch.ReleaseCandidate("flutter", "3.50.4$(id)", (3, 50, 4), "2026-12-19")
        with self.assertRaises(ValueError):
            sdk_watch.issue_title(bad_cand)
        with self.assertRaises(ValueError):
            sdk_watch.issue_body(bad_cand)

    def test_deduplicates_against_open_and_closed_issues(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_fake_repo(root, ["3.50.3"], ["3.14.4"])
            flutter_json = _flutter_feed([
                {"hash": "h1", "channel": "stable", "version": "3.50.4", "dart_sdk_version": "3.14.4", "release_date": "2026-12-19T00:00:00Z"},
                {"hash": "h2", "channel": "stable", "version": "3.51.0", "dart_sdk_version": "3.15.0", "release_date": "2026-12-19T00:00:00Z"},
            ])
            dart_stable = {"version": "3.15.0", "date": "2026-12-19"}

            # Simulate open "Add Flutter 3.50.4" and closed "Add Dart 3.15.0"; only "Add Flutter 3.51.0" is created.
            fake_issues = json.dumps([
                {"title": "Add Flutter 3.50.4"},
                {"title": "Add Dart 3.15.0"},
            ])
            calls: list[list[str]] = []

            def fake_run(cmd, input=None, capture_output=True, text=True, check=True):
                calls.append(cmd)
                if cmd[:3] == ["gh", "issue", "list"]:
                    return mock.Mock(stdout=fake_issues)
                if cmd[:3] == ["gh", "issue", "create"]:
                    return mock.Mock(stdout="https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/999\n")
                raise AssertionError(f"Unexpected cmd: {cmd}")

            with mock.patch("subprocess.run", side_effect=fake_run):
                _, _, created, skipped, _ = sdk_watch.run_watch(
                    repo_root=root,
                    flutter_json=flutter_json,
                    dart_stable_json=dart_stable,
                    dart_beta_json=None,
                    create_issues_flag=True,
                    gh_repo="SimpleSoftwareOrg/ai_rules_dart",
                )
            self.assertEqual(["Add Flutter 3.51.0"], created)
            self.assertEqual(["Add Flutter 3.50.4", "Add Dart 3.15.0"], skipped)
            list_searches = [c[c.index("--search") + 1] for c in calls if c[:3] == ["gh", "issue", "list"]]
            self.assertEqual(
                [
                    '"Add Flutter 3.50.4" in:title',
                    '"Add Flutter 3.51.0" in:title',
                    '"Add Dart 3.15.0" in:title',
                ],
                list_searches,
            )
            create_cmds = [c for c in calls if c[:3] == ["gh", "issue", "create"]]
            self.assertEqual(1, len(create_cmds))

    def test_rejects_unicode_digits_and_non_https_urls(self) -> None:
        self.assertIsNone(sdk_watch.parse_strict_version("٣.٥٠.٤"))
        self.assertIsNone(sdk_watch.parse_beta_version("٣.٥٠.٤-0.1.pre"))
        self.assertEqual("unknown", sdk_watch.sanitize_date("٢٠٢٦-١٢-١٩"))
        with mock.patch("urllib.request.urlopen") as urlopen_mock:
            for bad_url in (
                "http://storage.googleapis.com/dart-archive/VERSION",
                "file:///etc/passwd",
                "https:///missing-host",
            ):
                with self.assertRaises(ValueError):
                    sdk_watch.fetch_json(bad_url)
            urlopen_mock.assert_not_called()

    def test_fetch_error_exits_nonzero_and_creates_no_issue(self) -> None:
        with mock.patch("urllib.request.urlopen", side_effect=urllib.error.URLError("offline")), mock.patch(
            "subprocess.run"
        ) as sub_mock:
            with self.assertRaises(RuntimeError):
                sdk_watch.fetch_json(sdk_watch.FLUTTER_RELEASES_URL)
            sub_mock.assert_not_called()

    def test_reads_real_repo_versions_files(self) -> None:
        repo_root = Path(__file__).resolve().parents[2]
        flutter = sdk_watch.read_pinned_flutter(repo_root / "rules_flutter/flutter/private/versions.bzl")
        dart = sdk_watch.read_pinned_dart(repo_root / "rules_dart/dart/private/versions.bzl")
        self.assertIn((3, 50, 3), flutter)
        self.assertIn((3, 44, 8), flutter)
        self.assertIn((3, 14, 4), dart)


if __name__ == "__main__":
    unittest.main()
