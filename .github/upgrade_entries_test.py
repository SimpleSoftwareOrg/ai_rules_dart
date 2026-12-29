"""Tests of upgrade_entries.py in a repository of its own."""

import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().with_name("upgrade_entries.py")
# A commit hook sets GIT_DIR and others, and git would then act on the real repository.
ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
ENTRY = "### {}\n\n**Who is affected:** all.\n\n**Before / after:** a, b.\n\n**What to do:** nothing.\n"
PAGE = "# Upgrading\n\n## Breaking changes\n\n### 1.0.0: Old (rules_dart)\n\nText.\n"


class UpgradeEntries(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = pathlib.Path(temp.name)
        self.page = self.write("docs/upgrading.md", PAGE)
        self.write("docs/upgrading/unreleased/README.md", "# How to write one\n")
        self.git("init", "-q")

    def write(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        return file

    def entry(self, path, text):
        return self.write(f"docs/upgrading/unreleased/{path}", text)

    def git(self, *args):
        who = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(["git", *who, *args], cwd=self.root, env=ENV, check=True)

    def release(self, tag):
        self.git("add", "-A")
        self.git("commit", "-qm", tag)
        self.git("tag", tag)

    def sha(self, name):
        return subprocess.check_output(["git", "rev-parse", name], cwd=self.root, env=ENV)

    def run_script(self, *args):
        command = [sys.executable, "-I", str(SCRIPT), *args]
        run = subprocess.run(command, cwd=self.root, env=ENV, capture_output=True, text=True)
        return run.returncode, run.stdout + run.stderr

    def test_check(self):
        good = ENTRY.format("A `name` is gone")
        self.entry("rules_dart/good.md", good + "\n[a](https://example.com/b.md) [c](#c)\n")
        self.assertEqual(self.run_script("check"), (0, ""))
        for path, text, want in (
            ("loose.md", good, "must be <module>/<short-name>.md"),
            ("rules_rust/a.md", good, "must be <module>/<short-name>.md"),
            ("rules_dart/a.txt", good, "must be <module>/<short-name>.md"),
            ("rules_dart/a.md", "\n" + good, "must start with its title"),
            ("rules_dart/a.md", ENTRY.format("Unreleased: A"), "names a module or a version"),
            ("rules_dart/a.md", ENTRY.format("1.2.0: A"), "names a module or a version"),
            ("rules_dart/a.md", ENTRY.format("A (rules_dart)"), "names a module or a version"),
            ("rules_dart/a.md", good + "\n[a](../b.md)\n", "not a whole address"),
            ("rules_dart/a.md", good.replace("**Who", "Who"), "starts with **Who"),
            ("rules_dart/a.md", good.replace("**Before", "Before"), "starts with **Before"),
            ("rules_dart/a.md", good.replace("**What to do", "Do"), "starts with **What to do"),
        ):
            with self.subTest(path=path, want=want):
                file = self.entry(path, text)
                code, out = self.run_script("check")
                file.unlink()
                self.assertEqual((code, out.count("\n")), (1, 1), out)
                self.assertIn(want, out)

    def test_check_of_the_page(self):
        for text, want in (
            (PAGE + "\n### Unreleased: New (rules_dart)\n", "an unreleased entry goes to"),
            (PAGE.replace("## Breaking changes", "## Changes"), "must have the heading"),
        ):
            self.page.write_text(text, encoding="utf-8")
            code, out = self.run_script("check")
            self.assertEqual(code, 1)
            self.assertIn(want, out)

    def test_move(self):
        self.entry("rules_dart/b.md", ENTRY.format("B"))
        self.entry("rules_dart/a.md", ENTRY.format("A"))
        flutter = self.entry("rules_flutter/f.md", ENTRY.format("F"))
        self.release("rules_dart-v1.2.0")
        late = self.entry("rules_dart/late.md", ENTRY.format("Late"))
        self.entry("rules_dart/a.md", ENTRY.format("A, corrected"))
        code, out = self.run_script("move", "rules_dart", "1.2.0")
        folder = "docs/upgrading/unreleased/rules_dart"
        self.assertEqual((code, out), (0, f"moved {folder}/a.md\nmoved {folder}/b.md\n"))
        first = ENTRY.format("1.2.0: A, corrected (rules_dart)")
        second = ENTRY.format("1.2.0: B (rules_dart)")
        top = "## Breaking changes\n\n"
        want = PAGE.replace(top, f"{top}{first}\n{second}\n")
        self.assertEqual(self.page.read_text(encoding="utf-8"), want)
        self.assertEqual([p.name for p in late.parent.iterdir()], ["late.md"])
        self.assertTrue(flutter.exists())
        self.assertEqual(self.run_script("check"), (0, ""))
        self.assertEqual(self.run_script("move", "rules_dart", "1.2.0"), (0, ""))
        self.assertEqual(self.page.read_text(encoding="utf-8"), want)

    def test_a_name_used_again(self):
        file = self.entry("rules_dart/a.md", ENTRY.format("A"))
        self.release("rules_dart-v1.2.0")
        self.run_script("move", "rules_dart", "1.2.0")
        self.release("moved")
        page = self.page.read_text(encoding="utf-8")
        self.entry("rules_dart/a.md", ENTRY.format("Another"))
        self.release("again")
        self.assertEqual(self.run_script("move", "rules_dart", "1.2.0"), (0, ""))
        self.assertEqual(self.page.read_text(encoding="utf-8"), page)
        self.assertTrue(file.exists())

    def test_a_shallow_clone(self):
        self.entry("rules_dart/a.md", ENTRY.format("A"))
        self.release("old")
        self.git("tag", "rules_dart-v1.2.0")
        # A branch from before the point where the clone ends: its commit looks as if it added every file.
        self.git("checkout", "-qb", "side")
        self.entry("rules_dart/b.md", ENTRY.format("B"))
        self.release("side-tip")
        self.git("checkout", "-q", "-")
        self.entry("rules_dart/a.md", ENTRY.format("A, corrected"))
        self.release("main-tip")
        self.git("merge", "-q", "--no-ff", "-m", "Merge side", "side")
        shallow = self.root / ".git/shallow"
        for cuts, want in ((("main-tip", "side-tip"), 1), (("side-tip",), 0)):
            shallow.write_bytes(b"".join(map(self.sha, cuts)))
            with self.subTest(cuts=cuts):
                code, out = self.run_script("move", "rules_dart", "1.2.0")
                self.assertEqual((code, "--unshallow" in out, out.count("moved")), (want, want == 1, 1 - want), out)

    def test_refusals(self):
        self.entry("rules_dart/a.md", ENTRY.format("A"))
        self.release("rules_dart-v1.2.0")
        for args in ((), ("move",), ("move", "rules_rust", "1.2.0"), ("move", "rules_dart", "v1"),
                     ("move", "rules_dart", "1.3.0")):
            with self.subTest(args=args):
                self.assertNotEqual(self.run_script(*args)[0], 0)
                self.assertEqual(self.page.read_text(encoding="utf-8"), PAGE)


if __name__ == "__main__":
    unittest.main()
