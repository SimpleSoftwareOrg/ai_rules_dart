#!/usr/bin/env python3
"""Detects new stable Flutter and Dart SDK releases and opens tracking issues.

Reads currently pinned versions from:
  - rules_flutter/flutter/private/versions.bzl (FLUTTER_VERSIONS)
  - rules_dart/dart/private/versions.bzl (TOOL_VERSIONS)

Compares them per major.minor line against the official Flutter and Dart
release feeds (or local JSON files for testing), skipping lines held on purpose
(today: Flutter 3.44, see rules_flutter/docs/CHORES.md). Opens one GitHub issue
per missing release (`Add Flutter <version>` or `Add Dart <version>`) only if no
open or closed issue with that exact title already exists, and records the
newest beta releases in $GITHUB_STEP_SUMMARY only.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

FLUTTER_RELEASES_URL = "https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json"
DART_STABLE_URL = "https://storage.googleapis.com/dart-archive/channels/stable/release/latest/VERSION"
DART_BETA_URL = "https://storage.googleapis.com/dart-archive/channels/beta/release/latest/VERSION"

STRICT_VERSION_RE = re.compile(r"^([0-9]+)\.([0-9]+)\.([0-9]+)$")
BETA_VERSION_RE = re.compile(r"^([0-9]+)\.([0-9]+)\.([0-9]+)(?:-[0-9A-Za-z.]+)?$")
DATE_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:T[0-9:.]+Z?)?$")

# Minor lines held on purpose (see rules_flutter/docs/CHORES.md).
# 3.44 is held at 3.44.8 on the owner's word (2026-12-09).
HELD_FLUTTER_LINES: frozenset[tuple[int, int]] = frozenset({(3, 44)})
HELD_DART_LINES: frozenset[tuple[int, int]] = frozenset()

_DEFAULT_TIMEOUT_SECS = 20


@dataclasses.dataclass(frozen=True)
class ReleaseCandidate:
    """One validated stable release candidate from an upstream feed."""

    sdk: str  # "flutter" or "dart"
    version: str
    parsed: tuple[int, int, int]
    release_date: str
    dart_sdk_version: str = ""
    kind: str = ""  # "new_patch" or "new_line"

    @property
    def line(self) -> tuple[int, int]:
        return (self.parsed[0], self.parsed[1])


@dataclasses.dataclass(frozen=True)
class BetaSummary:
    """Newest beta version observed for the workflow summary."""

    sdk: str
    version: str
    release_date: str


def parse_strict_version(raw: object) -> tuple[int, int, int] | None:
    """Parses `major.minor.patch` strictly; rejects prereleases and control/injection text."""
    if not isinstance(raw, str):
        return None
    m = STRICT_VERSION_RE.fullmatch(raw)
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)))


def parse_beta_version(raw: object) -> tuple[int, int, int, tuple[tuple[int, str], ...]] | None:
    """Parses a beta version string safely (`X.Y.Z` or `X.Y.Z-pre.1`)."""
    if not isinstance(raw, str):
        return None
    m = BETA_VERSION_RE.fullmatch(raw)
    if not m:
        return None
    base = (int(m.group(1)), int(m.group(2)), int(m.group(3)))
    _, _, pre = raw.partition("-")
    if not pre:
        return (*base, ((1, ""),))
    segs = tuple((0, f"{int(p):09d}") if p.isdigit() else (1, p) for p in pre.split("."))
    return (*base, segs)


def sanitize_date(raw: object) -> str:
    """Returns `YYYY-MM-DD` when valid, else `'unknown'`."""
    if not isinstance(raw, str) or not DATE_RE.fullmatch(raw):
        return "unknown"
    return raw[:10]


def _extract_dict_block(text: str, marker: str) -> str:
    """Extracts lines of a top-level `<NAME> = { ... }` assignment in a `.bzl` file."""
    lines = text.splitlines()
    start = None
    for idx, line in enumerate(lines):
        if line.startswith(marker):
            start = idx + 1
            break
    if start is None:
        raise ValueError(f"Could not find {marker!r}")
    out: list[str] = []
    for line in lines[start:]:
        if line.startswith("}"):
            return "\n".join(out)
        out.append(line)
    raise ValueError(f"Unterminated block for {marker!r}")


def read_pinned_flutter(path: Path) -> set[tuple[int, int, int]]:
    """Reads pinned Flutter versions from `FLUTTER_VERSIONS`."""
    block = _extract_dict_block(path.read_text(encoding="utf-8"), "FLUTTER_VERSIONS = {")
    versions: set[tuple[int, int, int]] = set()
    for line in block.splitlines():
        m = re.match(r'^\s*"([^"]+)"\s*:\s*struct\(', line)
        if not m:
            continue
        parsed = parse_strict_version(m.group(1))
        if parsed is None:
            raise ValueError(f"Invalid Flutter version key in {path}: {m.group(1)!r}")
        versions.add(parsed)
    if not versions:
        raise ValueError(f"No Flutter versions found in {path}")
    return versions


def read_pinned_dart(path: Path) -> set[tuple[int, int, int]]:
    """Reads pinned Dart versions from `TOOL_VERSIONS`."""
    block = _extract_dict_block(path.read_text(encoding="utf-8"), "TOOL_VERSIONS = {")
    versions: set[tuple[int, int, int]] = set()
    for line in block.splitlines():
        m = re.match(r'^    "([^"]+)"\s*:\s*\{', line)
        if not m:
            continue
        parsed = parse_strict_version(m.group(1))
        if parsed is None:
            raise ValueError(f"Invalid Dart version key in {path}: {m.group(1)!r}")
        versions.add(parsed)
    if not versions:
        raise ValueError(f"No Dart versions found in {path}")
    return versions


def _strict_dart_field(raw: object) -> str:
    """Extracts a validated `X.Y.Z` Dart SDK version embedded in Flutter metadata."""
    if not isinstance(raw, str):
        return ""
    candidate = raw.strip().split(" ", 1)[0]
    parsed = parse_strict_version(candidate)
    if parsed is None:
        return ""
    return f"{parsed[0]}.{parsed[1]}.{parsed[2]}"


def parse_flutter_feed(payload: object) -> tuple[dict[tuple[int, int], ReleaseCandidate], BetaSummary | None]:
    """Extracts newest stable release per minor line and newest beta from Flutter JSON."""
    if not isinstance(payload, dict) or not isinstance(payload.get("releases"), list):
        raise ValueError("Invalid Flutter releases payload: expected object with 'releases' list")

    current_release = payload.get("current_release")
    if current_release is not None and not isinstance(current_release, dict):
        raise ValueError("Invalid Flutter releases payload: 'current_release' must be a dict")
    current_beta_hash = current_release.get("beta") if isinstance(current_release, dict) else None
    current_stable_hash = current_release.get("stable") if isinstance(current_release, dict) else None

    stable_by_line: dict[tuple[int, int], ReleaseCandidate] = {}
    betas: list[tuple[tuple, str, str, bool]] = []

    for entry in payload["releases"]:
        if not isinstance(entry, dict):
            continue
        if entry.get("retracted"):
            continue
        channel = entry.get("channel")
        if channel == "stable":
            raw_ver = entry.get("version")
            parsed = parse_strict_version(raw_ver)
            if parsed is None:
                # Current release pointing to an invalid stable version must fail closed.
                if current_stable_hash and entry.get("hash") == current_stable_hash:
                    raise ValueError(f"Invalid current stable Flutter version: {raw_ver!r}")
                continue
            ver = f"{parsed[0]}.{parsed[1]}.{parsed[2]}"
            cand = ReleaseCandidate(
                sdk="flutter",
                version=ver,
                parsed=parsed,
                release_date=sanitize_date(entry.get("release_date")),
                dart_sdk_version=_strict_dart_field(entry.get("dart_sdk_version")),
            )
            prev = stable_by_line.get(cand.line)
            if prev is None or cand.parsed > prev.parsed:
                stable_by_line[cand.line] = cand
        elif channel == "beta":
            raw_ver = entry.get("version")
            parsed_beta = parse_beta_version(raw_ver)
            if parsed_beta is None:
                continue
            assert isinstance(raw_ver, str)
            is_cur = bool(current_beta_hash and entry.get("hash") == current_beta_hash)
            betas.append((parsed_beta, raw_ver, sanitize_date(entry.get("release_date")), is_cur))

    beta_summary: BetaSummary | None = None
    current_betas = [b for b in betas if b[3]]
    if current_betas:
        chosen = current_betas[0]
        beta_summary = BetaSummary(sdk="flutter", version=chosen[1], release_date=chosen[2])
    elif betas:
        chosen = max(betas, key=lambda b: b[0])
        beta_summary = BetaSummary(sdk="flutter", version=chosen[1], release_date=chosen[2])

    return stable_by_line, beta_summary


def parse_dart_stable_feed(payload: object) -> dict[tuple[int, int], ReleaseCandidate]:
    """Extracts newest stable Dart release per minor line from Dart VERSION JSON."""
    entries: list[dict]
    if isinstance(payload, dict) and "version" in payload:
        entries = [payload]
    elif isinstance(payload, dict) and isinstance(payload.get("releases"), list):
        entries = payload["releases"]
    elif isinstance(payload, list):
        entries = payload
    else:
        raise ValueError("Invalid Dart stable payload")

    by_line: dict[tuple[int, int], ReleaseCandidate] = {}
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("Invalid Dart release entry")
        if entry.get("retracted"):
            continue
        raw_ver = entry.get("version")
        parsed = parse_strict_version(raw_ver)
        if parsed is None:
            raise ValueError(f"Invalid Dart stable version: {raw_ver!r}")
        ver = f"{parsed[0]}.{parsed[1]}.{parsed[2]}"
        cand = ReleaseCandidate(
            sdk="dart",
            version=ver,
            parsed=parsed,
            release_date=sanitize_date(entry.get("date") or entry.get("release_date")),
        )
        prev = by_line.get(cand.line)
        if prev is None or cand.parsed > prev.parsed:
            by_line[cand.line] = cand
    return by_line


def parse_dart_beta_feed(payload: object) -> BetaSummary | None:
    """Extracts newest beta Dart version for the job summary."""
    if payload is None:
        return None
    if not isinstance(payload, dict):
        raise ValueError("Invalid Dart beta payload")
    raw_ver = payload.get("version")
    if not raw_ver:
        return None
    if parse_beta_version(raw_ver) is None:
        raise ValueError(f"Invalid Dart beta version: {raw_ver!r}")
    assert isinstance(raw_ver, str)
    return BetaSummary(
        sdk="dart",
        version=raw_ver,
        release_date=sanitize_date(payload.get("date") or payload.get("release_date")),
    )


def find_missing_releases(
    pinned: set[tuple[int, int, int]],
    upstream_by_line: dict[tuple[int, int], ReleaseCandidate],
    held_lines: frozenset[tuple[int, int]],
) -> list[ReleaseCandidate]:
    """Compares pinned versions against upstream newest-per-line candidates."""
    if not pinned:
        return []
    pinned_by_line: dict[tuple[int, int], tuple[int, int, int]] = {}
    for ver in pinned:
        line = (ver[0], ver[1])
        if line not in pinned_by_line or ver > pinned_by_line[line]:
            pinned_by_line[line] = ver
    max_pinned_line = max(pinned_by_line)

    missing: list[ReleaseCandidate] = []
    for line in sorted(upstream_by_line):
        if line in held_lines:
            continue
        cand = upstream_by_line[line]
        if line in pinned_by_line:
            if cand.parsed > pinned_by_line[line]:
                missing.append(dataclasses.replace(cand, kind="new_patch"))
        elif line > max_pinned_line:
            missing.append(dataclasses.replace(cand, kind="new_line"))
    return missing


def issue_title(cand: ReleaseCandidate) -> str:
    """Returns canonical issue title after re-validating version format."""
    if parse_strict_version(cand.version) is None:
        raise ValueError(f"Refusing non-semver version in issue title: {cand.version!r}")
    sdk_name = "Flutter" if cand.sdk == "flutter" else "Dart"
    return f"Add {sdk_name} {cand.version}"


def issue_body(cand: ReleaseCandidate) -> str:
    """Formats deterministic, injection-safe issue instructions for updating the pinned SDK."""
    if parse_strict_version(cand.version) is None:
        raise ValueError(f"Refusing non-semver version in issue body: {cand.version!r}")
    major, minor, _ = cand.parsed
    kind_text = (
        f"New patch on listed line `{major}.{minor}`"
        if cand.kind == "new_patch"
        else f"New stable line `{major}.{minor}`"
    )
    if cand.sdk == "flutter":
        dart_line = cand.dart_sdk_version if cand.dart_sdk_version else "unknown"
        dart_cmd = cand.dart_sdk_version if cand.dart_sdk_version else "<dart-version>"
        api_dir = f"api_{major}_{minor}" if cand.kind == "new_patch" else "<assets_tool_api>"
        api_note = (
            ""
            if cand.kind == "new_patch"
            else "# For a new minor line, pick or add assets_tool_api in flutter/private/sdk_lines.bzl\n"
        )
        return (
            f"A new stable Flutter release is available.\n\n"
            f"- **Version**: `{cand.version}` ({kind_text})\n"
            f"- **Release date**: `{cand.release_date}`\n"
            f"- **Dart SDK in release**: `{dart_line}`\n\n"
            f"### Update commands\n\n"
            f"See rules_flutter/docs/CHORES.md and rules_dart/docs/CHORES.md for full release steps:\n\n"
            f"```sh\n"
            f"# In rules_flutter (with FLUTTER_REPO and extracted FLUTTER_SDK_DIR):\n"
            f"{api_note}"
            f"FLUTTER_REPO=<clone> FLUTTER_SDK_DIR=<extracted> ASSETS_TOOL_API={api_dir} \\\n"
            f"  bazel run //tools/update_flutter_version -- {cand.version}\n\n"
            f"# In rules_dart (for the release's Dart SDK):\n"
            f"bazel run //dart/private/tools:update_cross_sdk_versions -- {dart_cmd}\n"
            f"```\n"
        )
    return (
        f"A new stable Dart SDK release is available.\n\n"
        f"- **Version**: `{cand.version}` ({kind_text})\n"
        f"- **Release date**: `{cand.release_date}`\n\n"
        f"### Update command\n\n"
        f"See rules_dart/docs/CHORES.md for full release steps:\n\n"
        f"```sh\n"
        f"# In rules_dart:\n"
        f"bazel run //dart/private/tools:update_cross_sdk_versions -- {cand.version}\n"
        f"```\n"
    )


def format_summary(
    missing: list[ReleaseCandidate],
    betas: list[BetaSummary | None],
    created_titles: list[str],
    skipped_titles: list[str],
) -> str:
    """Renders Markdown summary (beta versions go here only, never into issues)."""
    lines = ["## SDK Release Watch", ""]
    if missing:
        lines.append("### Missing stable releases")
        for cand in missing:
            title = issue_title(cand)
            status = "opened" if title in created_titles else ("already tracked" if title in skipped_titles else "dry-run")
            extra = f", Dart `{cand.dart_sdk_version}`" if cand.dart_sdk_version else ""
            lines.append(f"- `{title}` (`{cand.release_date}`{extra}) — {status}")
        lines.append("")
    else:
        lines.append("No new stable Flutter or Dart releases outside held lines.")
        lines.append("")

    valid_betas = [b for b in betas if b is not None]
    if valid_betas:
        lines.append("### Newest beta channels (summary only)")
        for b in valid_betas:
            label = "Flutter" if b.sdk == "flutter" else "Dart"
            lines.append(f"- {label} beta: `{b.version}` (`{b.release_date}`)")
        lines.append("")
    return "\n".join(lines)


def fetch_json(url: str) -> object:
    """Fetches JSON over HTTPS cleanly; fails closed on invalid schemes, network, or JSON errors."""
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme != "https" or not parsed.netloc:
        raise ValueError(f"Refusing non-HTTPS URL: {url!r}")
    req = urllib.request.Request(url, headers={"User-Agent": "ai_rules_dart-sdk-watch/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=_DEFAULT_TIMEOUT_SECS) as resp:
            if resp.status != 200:
                raise RuntimeError(f"HTTP {resp.status} fetching {url}")
            return json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"Failed fetching {url}: {exc}") from exc


def list_existing_issue_titles(repo: str, candidate_titles: list[str] | tuple[str, ...]) -> set[str]:
    """Queries open and closed issues per exact candidate title so historical issues never truncate dedup."""
    titles: set[str] = set()
    for candidate in dict.fromkeys(candidate_titles):
        proc = subprocess.run(
            [
                "gh",
                "issue",
                "list",
                "--repo",
                repo,
                "--state",
                "all",
                "--search",
                f'"{candidate}" in:title',
                "--limit",
                "50",
                "--json",
                "title",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        items = json.loads(proc.stdout)
        if not isinstance(items, list):
            raise RuntimeError("Unexpected gh issue list output")
        for item in items:
            if isinstance(item, dict) and isinstance(item.get("title"), str):
                titles.add(item["title"])
    return titles


def create_issue(repo: str, title: str, body: str) -> str:
    """Creates a GitHub issue with untrusted data never touching shell interpolation."""
    proc = subprocess.run(
        ["gh", "issue", "create", "--repo", repo, "--title", title, "--body-file", "-"],
        input=body,
        capture_output=True,
        text=True,
        check=True,
    )
    return proc.stdout.strip()


def run_watch(
    *,
    repo_root: Path,
    flutter_json: object,
    dart_stable_json: object,
    dart_beta_json: object | None,
    create_issues_flag: bool,
    gh_repo: str | None,
    held_flutter: frozenset[tuple[int, int]] = HELD_FLUTTER_LINES,
    held_dart: frozenset[tuple[int, int]] = HELD_DART_LINES,
) -> tuple[list[ReleaseCandidate], list[BetaSummary | None], list[str], list[str], str]:
    """Evaluates missing releases and optionally creates missing GitHub issues."""
    pinned_flutter = read_pinned_flutter(repo_root / "rules_flutter/flutter/private/versions.bzl")
    pinned_dart = read_pinned_dart(repo_root / "rules_dart/dart/private/versions.bzl")

    flutter_by_line, flutter_beta = parse_flutter_feed(flutter_json)
    dart_by_line = parse_dart_stable_feed(dart_stable_json)
    dart_beta = parse_dart_beta_feed(dart_beta_json)

    missing = find_missing_releases(pinned_flutter, flutter_by_line, held_flutter) + find_missing_releases(
        pinned_dart, dart_by_line, held_dart
    )

    created: list[str] = []
    skipped: list[str] = []
    if create_issues_flag and missing:
        if not gh_repo:
            raise RuntimeError("REPO must be set when --create-issues is enabled")
        candidate_titles = [issue_title(cand) for cand in missing]
        existing = list_existing_issue_titles(gh_repo, candidate_titles)
        for cand, title in zip(missing, candidate_titles):
            if title in existing:
                skipped.append(title)
                continue
            create_issue(gh_repo, title, issue_body(cand))
            created.append(title)
            existing.add(title)

    betas = [flutter_beta, dart_beta]
    summary = format_summary(missing, betas, created, skipped)
    return missing, betas, created, skipped, summary


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Watch official Flutter and Dart releases.")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2], help="Repository root.")
    parser.add_argument("--fetch", action="store_true", help="Fetch live feeds over HTTPS.")
    parser.add_argument("--flutter-json", type=Path, help="Local Flutter releases JSON file.")
    parser.add_argument("--dart-stable-json", type=Path, help="Local Dart stable VERSION JSON file.")
    parser.add_argument("--dart-beta-json", type=Path, help="Optional local Dart beta VERSION JSON file.")
    parser.add_argument("--create-issues", action="store_true", help="Open deduplicated GitHub issues via gh.")
    parser.add_argument("--repo", default=os.environ.get("REPO", ""), help="GitHub owner/repo.")
    args = parser.parse_args(argv)

    if args.fetch:
        flutter_payload = fetch_json(FLUTTER_RELEASES_URL)
        dart_stable_payload = fetch_json(DART_STABLE_URL)
        dart_beta_payload = fetch_json(DART_BETA_URL)
    else:
        if not args.flutter_json or not args.dart_stable_json:
            parser.error("Provide --fetch or both --flutter-json and --dart-stable-json")
        flutter_payload = json.loads(args.flutter_json.read_text(encoding="utf-8"))
        dart_stable_payload = json.loads(args.dart_stable_json.read_text(encoding="utf-8"))
        dart_beta_payload = (
            json.loads(args.dart_beta_json.read_text(encoding="utf-8")) if args.dart_beta_json else None
        )

    _, _, _, _, summary = run_watch(
        repo_root=args.root,
        flutter_json=flutter_payload,
        dart_stable_json=dart_stable_payload,
        dart_beta_json=dart_beta_payload,
        create_issues_flag=args.create_issues,
        gh_repo=args.repo,
    )
    print(summary)
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with Path(summary_path).open("a", encoding="utf-8") as fh:
            fh.write(summary + "\n")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:  # noqa: BLE001 - exit non-zero cleanly without opening issues
        print(f"sdk_watch error: {exc}", file=sys.stderr)
        raise SystemExit(1) from exc
