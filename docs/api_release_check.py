#!/usr/bin/env python3
"""Fails when a line of <module>/docs/api.txt went away since the last release without a breaking mark.

Each module's docs/api.txt (written by `python3 -I docs/public_api_test.py --update`) is its public API, one line
per item. This compares the file at HEAD with the file at the module's last release tag reachable from HEAD
(`rules_dart-v*`, `rules_flutter-v*`):

- A line of the release that is not at HEAD (removed, or changed: a new default, type or file is a new line) needs
  a commit between the tag and HEAD whose title has the breaking mark (`feat!: ...`, `fix(scope)!: ...`) and whose
  change to that api.txt removes the line. Each such line without one fails the check, named.
- A line that was experimental or beta at the release needs nothing (docs/API-STABILITY.md), and neither does an
  added line. A status mark that changes (say, a line becomes `[deprecated]`) is no removal.
- A tag without the file (the first release with one) passes with a notice.

The upgrade entry a breaking commit needs is the commit-message check's job once #927 lands; this check only asks
for the mark.

Run from the repository root (CI runs `--check` in the PR commit messages job):

    python3 -I docs/api_release_check.py           # the unit tests (the `api-release-check` hook)
    python3 -I docs/api_release_check.py --check [--head REV]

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
    gone = [line for line, status in old.items() if line not in new and status not in EXEMPT]
    marked = set()
    for title, diff in commits:
        if BREAKING.match(title):
            marked |= removed_lines(diff)
    return sorted(line for line in gone if line not in marked)


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def last_release(module, head):
    try:
        return git("describe", "--tags", "--abbrev=0", "--match", module + "-v*", head).strip()
    except subprocess.CalledProcessError:
        return None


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


def check(head):
    """Messages for every module; the first item says whether the check failed."""
    failed, lines = False, []
    for module in MODULES:
        path = API_TEXT % module
        tag = last_release(module, head)
        if tag is None:
            lines.append("%s: no %s-v* release tag before %s; nothing to compare." % (path, module, head))
            continue
        old = file_at(tag, path)
        if old is None:
            lines.append("%s: %s has no such file (the first release with one); nothing to compare." % (path, tag))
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
            "%s: %d line(s) of %s are gone or changed, and no commit marked breaking removes them. Put `!` in the title "
            "of the commit that removes each one (`feat!: ...`), with its upgrade entry, or keep the API as it was:"
            % (path, len(bad), tag)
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

    def test_titles_with_and_without_the_mark(self):
        for title in ("feat!: x", "fix(rules_dart)!: x", "refactor!: x"):
            self.assertTrue(BREAKING.match(title), title)
        for title in ("feat: x!", "feat(!): x", "fixup! feat!: x", "Merge pull request #1"):
            self.assertFalse(BREAKING.match(title), title)


def main(argv):
    if argv[1:2] == ["--check"]:
        head = "HEAD"
        if argv[2:3] == ["--head"] and len(argv) == 4:
            head = argv[3]
        elif argv[2:]:
            print("usage: python3 -I docs/api_release_check.py [--check [--head REV]]", file=sys.stderr)
            return 2
        failed, lines = check(head)
        for line in lines:
            print(line)
        return 1 if failed else 0
    if argv[1:]:
        print("usage: python3 -I docs/api_release_check.py [--check [--head REV]]", file=sys.stderr)
        return 2
    result = unittest.main(argv=argv[:1], exit=False, verbosity=1).result
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
