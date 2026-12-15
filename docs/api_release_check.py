#!/usr/bin/env python3
"""Fails when a line of <module>/docs/api.txt went away since the last release without a breaking mark.

Each module's docs/api.txt (written by `python3 -I docs/public_api_test.py --update`) is its public API, one line
per item. This compares the file at HEAD with the file at the module's last release: the highest-versioned
`rules_dart-v*` or `rules_flutter-v*` tag reachable from the fork point of the pull request (`git merge-base` of
`--base` and `--head`), so a release made after the pull request branched off does not count against it:

- A line of the release that is not at HEAD (removed, or changed: a new default, type or file is a new line) needs
  a commit between the tag and HEAD whose title has the breaking mark (`feat!: ...`, `fix(scope)!: ...`) and whose
  change to that api.txt removes the line. Each such line without one fails the check, named.
- A line that was experimental or beta at the release needs nothing (docs/API-STABILITY.md), and neither does an
  added line or a stable line that becomes `[deprecated]`. A stable line that becomes experimental or beta is a
  change: otherwise it could go in the next release without a mark.
- It passes without comparing only when no release tag of the module has the file; it checks every tag. No tag
  at all, or a shallow clone, fails: the history to compare with is missing (it fetches the tags once first).

The upgrade entry a breaking commit needs is the commit-message check's job once #927 lands; this check only asks
for the mark.

Run from the repository root (CI runs `--check` in the PR commit messages job):

    python3 -I docs/api_release_check.py           # the unit tests (the `api-release-check` hook)
    python3 -I docs/api_release_check.py --check [--base REV] [--head REV]

Standard library only.
"""

import os
import re
import subprocess
import sys
import unittest

# The working directory: CI runs the base commit's copy of this file from outside the checkout.
ROOT = os.getcwd()
MODULES = ("rules_dart", "rules_flutter")
API_TEXT = "%s/docs/api.txt"
# The conventional commit title with the breaking mark, as rules_dart/tools/changelog reads it.
BREAKING = re.compile(r"^[a-z]+(\([^)]+\))?!: \S")
STATUS = re.compile(r" \[(experimental|beta|deprecated)\]$")
EXEMPT = ("experimental", "beta")


def api_lines(text):
    """{line without its status mark: status} of the API lines of an api.txt (comments and blanks dropped)."""
    out = {}
    for line in text.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        m = STATUS.search(line)
        out[line[: m.start()] if m else line] = m.group(1) if m else ""
    return out


def removed_lines(diff):
    """The API lines (without status marks) a unified diff of an api.txt removes."""
    out = set()
    for line in diff.splitlines():
        if line.startswith("-") and not line.startswith("---"):
            out.update(api_lines(line[1:]))
    return out


def unmarked_removals(old_text, new_text, commits):
    """The lines of old_text gone from new_text that no breaking commit removes, sorted.

    commits: (title, diff of the api.txt) of each commit since the release.
    """
    old, new = api_lines(old_text), api_lines(new_text)
    # Gone, or stable at the release and experimental or beta now: the next release could drop it unmarked.
    gone = [
        line
        for line, status in old.items()
        if status not in EXEMPT and (line not in new or new[line] in EXEMPT)
    ]
    marked = set()
    for title, diff in commits:
        if BREAKING.match(title):
            marked |= removed_lines(diff)
    return sorted(line for line in gone if line not in marked)


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def set_root(path):
    global ROOT
    ROOT = path


VERSION = re.compile(r"-v(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?$")


def version_key(tag):
    """A sort key by SemVer: a pre-release sorts before its release; None for a tag that is no version."""
    m = VERSION.search(tag)
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), 0 if m.group(4) else 1, m.group(4) or "")


def release_tags(module, base):
    """The module's release tags reachable from base, highest version first."""
    tags = [t for t in git("tag", "--merged", base, "--list", module + "-v*").split() if version_key(t)]
    return sorted(tags, key=version_key, reverse=True)


def file_at(rev, path):
    try:
        return git("show", "%s:%s" % (rev, path))
    except subprocess.CalledProcessError:
        return None


def commits_since(tag, head, path):
    out = []
    for sha in git("rev-list", "%s..%s" % (tag, head), "--", path).split():
        title = git("log", "-1", "--format=%s", sha).strip()
        out.append((title, git("show", "--format=", "--unified=0", sha, "--", path)))
    return out


def check(base, head):
    """(failed, messages) for every module."""
    if git("rev-parse", "--is-shallow-repository").strip() == "true":
        return True, ["api_release_check: this clone is shallow, so the releases to compare with are missing; "
                      "fetch the whole history and the tags (actions/checkout: fetch-depth: 0)."]
    # The fork point: a release on the base branch after it is not in the pull request's history.
    base = git("merge-base", base, head).strip()
    if not any(release_tags(m, base) for m in MODULES):
        # A clone without tags: fetch them once, then the check decides.
        subprocess.run(["git", "fetch", "--quiet", "--tags", "origin"], cwd=ROOT, check=False)
    failed, lines = False, []
    for module in MODULES:
        path = API_TEXT % module
        tags = release_tags(module, base)
        if not tags:
            failed = True
            lines.append("%s: no %s-v* tag is reachable from %s, so there is no release to compare with; fetch "
                         "the tags (git fetch --tags)." % (path, module, base))
            continue
        tag = tags[0]
        old = file_at(tag, path)
        if old is None:
            having = [t for t in tags[1:] if file_at(t, path) is not None]
            if having:
                failed = True
                lines.append("%s: %s, the last release, has no such file, but %s has: compare by hand." % (path, tag, having[0]))
            else:
                lines.append("%s: none of the %d %s-v* releases (the last is %s) has the file; nothing to compare."
                             % (path, len(tags), module, tag))
            continue
        new = file_at(head, path)
        if new is None:
            failed = True
            lines.append("%s: gone at %s, but %s has it. Write it again with python3 -I docs/public_api_test.py --update." % (path, head, tag))
            continue
        bad = unmarked_removals(old, new, commits_since(tag, head, path))
        if not bad:
            lines.append("%s: every line of %s that is gone is experimental, beta or removed by a breaking commit." % (path, tag))
            continue
        failed = True
        lines.append(
            "%s: %d line(s) of %s are gone or changed (or no longer stable), and no commit marked breaking removes "
            "them. Put `!` in the title of the commit that removes each one (`feat!: ...`), with its upgrade entry, "
            "or keep the API as it was:" % (path, len(bad), tag)
        )
        lines.extend("  - " + line for line in bad)
    return failed, lines


class UnmarkedRemovalsTest(unittest.TestCase):
    OLD = (
        "# header\n"
        "@rules_x//x:defs.bzl lib rule\n"
        "@rules_x//x:defs.bzl lib attr srcs LABEL_LIST default=[]\n"
        "@rules_x//x:defs.bzl lib attr mode STRING default=\"a\" [experimental]\n"
        "@rules_x//x:defs.bzl app attr cpu STRING default=\"arm\" [beta]\n"
        "flag @rules_x//x:on bool_flag default=False\n"
    )

    def test_renamed_attribute_without_mark_is_named(self):
        new = self.OLD.replace("attr srcs", "attr sources")
        diff = "-@rules_x//x:defs.bzl lib attr srcs LABEL_LIST default=[]\n+@rules_x//x:defs.bzl lib attr sources LABEL_LIST default=[]\n"
        self.assertEqual(
            ["@rules_x//x:defs.bzl lib attr srcs LABEL_LIST default=[]"],
            unmarked_removals(self.OLD, new, [("feat: rename srcs", diff)]),
        )

    def test_breaking_commit_that_removes_the_line_covers_it(self):
        new = self.OLD.replace("attr srcs", "attr sources")
        diff = "-@rules_x//x:defs.bzl lib attr srcs LABEL_LIST default=[]\n"
        self.assertEqual([], unmarked_removals(self.OLD, new, [("feat(x)!: rename srcs", diff)]))

    def test_breaking_commit_that_removes_another_line_does_not(self):
        new = self.OLD.replace("default=False", "default=True")
        diff = "-@rules_x//x:defs.bzl lib attr srcs LABEL_LIST default=[]\n"
        self.assertEqual(
            ["flag @rules_x//x:on bool_flag default=False"],
            unmarked_removals(self.OLD, new, [("feat!: drop srcs", diff)]),
        )

    def test_new_default_is_a_change(self):
        new = self.OLD.replace("LABEL_LIST default=[]", "LABEL_LIST default=[\"a\"]")
        self.assertEqual(1, len(unmarked_removals(self.OLD, new, [])))

    def test_move_to_internal_folder_is_a_removal(self):
        new = self.OLD.replace("@rules_x//x:defs.bzl lib rule", "@rules_x//x/internal:defs.bzl lib rule")
        self.assertEqual(["@rules_x//x:defs.bzl lib rule"], unmarked_removals(self.OLD, new, []))

    def test_experimental_and_beta_change_freely(self):
        new = "\n".join(l for l in self.OLD.splitlines() if "mode" not in l and "cpu" not in l) + "\n"
        self.assertEqual([], unmarked_removals(self.OLD, new, []))

    def test_added_line_and_new_status_need_nothing(self):
        new = self.OLD.replace("default=[]\n", "default=[] [deprecated]\n") + "@rules_x//x:defs.bzl lib attr deps LABEL_LIST default=[]\n"
        self.assertEqual([], unmarked_removals(self.OLD, new, []))

    def test_stable_to_experimental_needs_the_mark(self):
        new = self.OLD.replace("default=[]\n", "default=[] [experimental]\n")
        line = "@rules_x//x:defs.bzl lib attr srcs LABEL_LIST default=[]"
        self.assertEqual([line], unmarked_removals(self.OLD, new, []))
        self.assertEqual([], unmarked_removals(self.OLD, new, [("feat!: srcs is experimental", "-" + line + "\n")]))

    def test_versions_sort_by_semver(self):
        tags = ["rules_x-v0.9.0", "rules_x-v0.10.0", "rules_x-v0.10.0-rc.1", "rules_x-v0.51.0", "rules_x-v0.50.0", "rules_x-vnext"]
        ordered = sorted((t for t in tags if version_key(t)), key=version_key, reverse=True)
        self.assertEqual(["rules_x-v0.51.0", "rules_x-v0.50.0", "rules_x-v0.10.0", "rules_x-v0.10.0-rc.1", "rules_x-v0.9.0"], ordered)

    def test_titles_with_and_without_the_mark(self):
        for title in ("feat!: x", "fix(rules_dart)!: x", "refactor!: x"):
            self.assertTrue(BREAKING.match(title), title)
        for title in ("feat: x!", "feat(!): x", "fixup! feat!: x", "Merge pull request #1"):
            self.assertFalse(BREAKING.match(title), title)


USAGE = "usage: python3 -I docs/api_release_check.py [--check [--base REV] [--head REV]]"


class CheckInRepositoryTest(unittest.TestCase):
    """check() on a small repository: a pull request behind a newer release is compared with its own."""

    def test_pull_request_behind_a_newer_release(self):
        import tempfile

        old_root = ROOT
        with tempfile.TemporaryDirectory() as root:
            def run(*args):
                subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)

            def write(text):
                os.makedirs(os.path.join(root, "rules_dart/docs"), exist_ok=True)
                with open(os.path.join(root, API_TEXT % "rules_dart"), "w") as f:
                    f.write(text)
                run("add", "-A")

            run("init", "-q", "-b", "main")
            run("config", "user.email", "t@example.com")
            run("config", "user.name", "t")
            write("@r//x:defs.bzl a function\n@r//x:defs.bzl a param old default=1\n")
            run("commit", "-qm", "chore: one")
            run("tag", "rules_dart-v1.0.0")
            run("tag", "rules_flutter-v1.0.0")
            run("checkout", "-qb", "pr")
            write("@r//x:defs.bzl a function\n@r//x:defs.bzl a param old default=1\n@r//x:defs.bzl b function\n")
            run("commit", "-qm", "feat: add b")
            run("checkout", "-q", "main")
            write("@r//x:defs.bzl a function\n@r//x:defs.bzl a param new default=1\n")
            run("commit", "-qm", "feat!: rename old")
            run("tag", "rules_dart-v2.0.0")
            try:
                set_root(root)
                failed, lines = check("main", "pr")
                self.assertFalse(failed, lines)
                self.assertIn("rules_dart-v1.0.0", lines[0])
                # On main itself the newest release counts, and its own rename was marked.
                failed, lines = check("main", "main")
                self.assertFalse(failed, lines)
                self.assertIn("rules_dart-v2.0.0", lines[0])
                # The pull request drops a line of its own release without the mark: named.
                run("checkout", "-q", "pr")
                write("@r//x:defs.bzl a function\n@r//x:defs.bzl b function\n")
                run("commit", "-qm", "feat: drop old")
                failed, lines = check("main", "pr")
                self.assertTrue(failed)
                self.assertIn("  - @r//x:defs.bzl a param old default=1", lines)
            finally:
                set_root(old_root)


def main(argv):
    if argv[1:2] == ["--check"]:
        opts, rest = {"--base": "HEAD", "--head": "HEAD"}, argv[2:]
        while len(rest) >= 2 and rest[0] in opts:
            opts[rest[0]], rest = rest[1], rest[2:]
        if rest:
            print(USAGE, file=sys.stderr)
            return 2
        failed, lines = check(opts["--base"], opts["--head"])
        for line in lines:
            print(line)
        return 1 if failed else 0
    if argv[1:]:
        print(USAGE, file=sys.stderr)
        return 2
    result = unittest.main(argv=argv[:1], exit=False, verbosity=1).result
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
