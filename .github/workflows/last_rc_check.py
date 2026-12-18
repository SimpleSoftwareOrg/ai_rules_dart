#!/usr/bin/env python3
"""Decides whether `USE_BAZEL_VERSION=last_rc` is newer than the newest Bazel release.

Bazelisk's `last_rc` picks the newest release candidate, which is older than the
newest final release whenever a release is out and no newer release candidate
exists yet (e.g. `10.0.0rc4` after `10.0.0` ships). In that case the nightly
`last_rc` jobs should skip rather than re-testing an older RC.

Outputs `run=true|false` (and `version=<tag>` when found) in GitHub Actions
output format on stdout, and logs the reason to stderr. Fails open (`run=true`)
on transient GitHub API errors so required `changes` jobs never fail on an
upstream API hiccup.
"""

import json
import os
import re
import subprocess
import sys

FINAL_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
RC_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)rc(\d+)$")


def parse_releases(releases: list[dict]) -> tuple[bool, str, str, str]:
    """Return (should_run, reason, rc_tag, release_tag) from GitHub releases JSON."""
    finals: list[tuple[tuple[int, int, int], str]] = []
    rcs: list[tuple[tuple[int, int, int, int], str]] = []
    for entry in releases:
        if entry.get("draft"):
            continue
        tag = str(entry.get("tag_name") or "").strip()
        if not tag:
            continue
        m_rc = RC_RE.fullmatch(tag)
        if m_rc:
            ver = (int(m_rc[1]), int(m_rc[2]), int(m_rc[3]), int(m_rc[4]))
            rcs.append((ver, tag))
            continue
        if not entry.get("prerelease"):
            m_final = FINAL_RE.fullmatch(tag)
            if m_final:
                finals.append(((int(m_final[1]), int(m_final[2]), int(m_final[3])), tag))

    if not rcs:
        latest_tag = max(finals)[1] if finals else ""
        return False, f"no release candidate found (newest release: {latest_tag or 'none'})", "", latest_tag

    newest_rc_ver, rc_tag = max(rcs)
    if not finals:
        return True, f"running {rc_tag} (no final release found)", rc_tag, ""

    newest_final_ver, latest_tag = max(finals)
    if newest_rc_ver[:3] > newest_final_ver:
        return True, f"running {rc_tag} (> newest release {latest_tag})", rc_tag, latest_tag
    return False, f"skipping {rc_tag} (<= newest release {latest_tag})", rc_tag, latest_tag


def fetch_releases() -> list[dict]:
    """Query Bazel releases via gh api."""
    proc = subprocess.run(
        ["gh", "api", "repos/bazelbuild/bazel/releases?per_page=50"],
        capture_output=True,
        text=True,
        check=True,
        env=os.environ,
    )
    data = json.loads(proc.stdout)
    if not isinstance(data, list):
        raise ValueError("unexpected releases payload")
    return data


def main() -> int:
    try:
        releases = fetch_releases()
        should_run, reason, rc_tag, _ = parse_releases(releases)
    except Exception as exc:  # noqa: BLE001 - fail open on transient API errors
        print(f"::warning::last_rc_check: failed to query Bazel releases ({exc}); running last_rc anyway", file=sys.stderr)
        print("run=true")
        return 0

    print(f"last_rc_check: {reason}", file=sys.stderr)
    print(f"run={'true' if should_run else 'false'}")
    if rc_tag:
        print(f"version={rc_tag}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
