#!/usr/bin/env python3
"""Unit tests for last_rc_check.py. Offline, stdlib only."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import last_rc_check


class ParseReleasesTest(unittest.TestCase):
    def test_rc_newer_than_release_runs(self):
        releases = [
            {"tag_name": "9.3.3", "prerelease": False, "draft": False},
            {"tag_name": "9.4.0rc2", "prerelease": True, "draft": False},
            {"tag_name": "10.0.0rc4", "prerelease": True, "draft": False},
        ]
        should_run, reason, rc_tag, rel_tag = last_rc_check.parse_releases(releases)
        self.assertTrue(should_run)
        self.assertEqual(rc_tag, "10.0.0rc4")
        self.assertEqual(rel_tag, "9.3.3")
        self.assertIn("running 10.0.0rc4", reason)

    def test_rc_older_than_or_same_as_release_skips(self):
        for releases in (
            [
                {"tag_name": "10.0.0", "prerelease": False, "draft": False},
                {"tag_name": "10.0.0rc4", "prerelease": True, "draft": False},
            ],
            [
                {"tag_name": "10.0.0", "prerelease": False, "draft": False},
                {"tag_name": "9.4.0rc2", "prerelease": True, "draft": False},
            ],
            [
                {"tag_name": "9.3.3", "prerelease": False, "draft": False},
                {"tag_name": "9.3.3rc1", "prerelease": True, "draft": False},
            ],
        ):
            should_run, reason, _, _ = last_rc_check.parse_releases(releases)
            self.assertFalse(should_run, reason)
            self.assertIn("skipping", reason)

    def test_next_minor_rc_after_major_release_runs(self):
        releases = [
            {"tag_name": "10.0.0", "prerelease": False, "draft": False},
            {"tag_name": "10.1.0rc1", "prerelease": True, "draft": False},
        ]
        should_run, _, rc_tag, rel_tag = last_rc_check.parse_releases(releases)
        self.assertTrue(should_run)
        self.assertEqual(rc_tag, "10.1.0rc1")
        self.assertEqual(rel_tag, "10.0.0")

    def test_draft_rc_ignored(self):
        releases = [
            {"tag_name": "10.0.0", "prerelease": False, "draft": False},
            {"tag_name": "10.1.0rc1", "prerelease": True, "draft": True},
        ]
        should_run, reason, rc_tag, _ = last_rc_check.parse_releases(releases)
        self.assertFalse(should_run)
        self.assertEqual(rc_tag, "")
        self.assertIn("no release candidate found", reason)


class CliFailOpenTest(unittest.TestCase):
    def test_api_failure_fails_open(self):
        script = Path(__file__).resolve().with_name("last_rc_check.py")
        with tempfile.TemporaryDirectory() as d:
            bin_dir = Path(d) / "bin"
            bin_dir.mkdir()
            gh = bin_dir / "gh"
            gh.write_text("#!/usr/bin/env bash\nexit 1\n", encoding="utf-8")
            gh.chmod(0o755)
            env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}"}
            proc = subprocess.run(
                ["python3", "-I", str(script)],
                capture_output=True,
                text=True,
                check=False,
                env=env,
            )
            self.assertEqual(proc.returncode, 0)
            self.assertEqual(proc.stdout.strip(), "run=true")
            self.assertIn("running last_rc anyway", proc.stderr)


if __name__ == "__main__":
    unittest.main()
