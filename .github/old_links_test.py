"""Guard: no tracked text file links to the repositories this one left behind (issue #443).

`Mivr/ai_rules_flutter` is archived: its private security report form refuses every report, and its other pages show a
read-only past. `Mivr/ai_rules_dart` is this repository's old name; its links work only through GitHub's redirect,
which ends the day somebody takes the name. Every link goes to https://github.com/SimpleSoftwareOrg/ai_rules_dart.

The scan covers every tracked file git does not take for binary (`git grep -I`), whatever its type, ignoring case.
A line that has to keep an old link (history, recorded test data) goes into ALLOWED with the reason.

Also: the three SECURITY.md files (root, and the copy each release archive carries) are the same text.

Run: python3 -I .github/old_links_test.py   (no network, under a second; the `old-links-test` hook of
.pre-commit-config.yaml runs it on every commit and in dart-ci's `pre-commit` job)
"""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Split so that this file does not hold the text it looks for.
OLD = "github.com/" "Mivr/ai_rules_"
NEW = "https://github.com/SimpleSoftwareOrg/ai_rules_dart"
# (path, text the line must contain, reason). Each entry must still match a line, so a stale one is reported.
ALLOWED = (
    ("rules_dart/.github/workflows/release_gate_test.sh", '"blob_href":"https://' + OLD + "dart/blob/",
     "check-run annotations recorded from GitHub's API before the move"),
    ("rules_flutter/.github/workflows/release_gate_test.sh", '"blob_href":"https://' + OLD + "dart/blob/",
     "check-run annotations recorded from GitHub's API before the move"),
)
SECURITY = ("SECURITY.md", "rules_dart/SECURITY.md", "rules_flutter/SECURITY.md")


def old_links(root: Path, allowed=ALLOWED, env=None):
    """(hits, unused): `path:line:text` of each line with an old link that no entry allows, and the entries that
    allow no line."""
    out = subprocess.run(["git", "grep", "-I", "-n", "-i", "-F", "-e", OLD], cwd=root, env=env, capture_output=True,
                         text=True)
    if out.returncode not in (0, 1):
        raise RuntimeError("git grep failed: " + out.stderr)
    hits, used = [], set()
    for line in out.stdout.splitlines():
        path, _, text = line.split(":", 2)
        entry = next((a for a in allowed if a[0] == path and a[1] in text), None)
        if entry is None:
            hits.append(line)
        else:
            used.add(entry)
    return hits, [a for a in allowed if a not in used]


class OldLinksTest(unittest.TestCase):
    def test_no_old_links(self):
        hits, unused = old_links(ROOT)
        self.assertEqual(hits, [], "links to an archived or renamed repository; use %s instead" % NEW)
        self.assertEqual(unused, [], "ALLOWED entries that match no line any more: remove them")

    def test_security_policies_agree(self):
        texts = {p: (ROOT / p).read_text(encoding="utf-8") for p in SECURITY}
        self.assertIn(NEW + "/security/advisories/new", texts["SECURITY.md"])
        for p in SECURITY[1:]:
            self.assertEqual(texts[p], texts["SECURITY.md"], p + " differs from SECURITY.md")

    def test_scan_finds_a_new_old_link(self):
        with tempfile.TemporaryDirectory() as d:
            repo = Path(d)
            # A commit hook runs with GIT_DIR and GIT_INDEX_FILE set: they would point these calls at the real index.
            env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
            subprocess.run(["git", "init", "-q", str(repo)], env=env, check=True)
            (repo / "a.sh").write_text("ok\nclone https://" + OLD + "dart.git\n")
            (repo / "b.dart").write_text("// HTTPS://" + OLD.upper() + "FLUTTER/issues/1\n")
            (repo / "c.md").write_text("see " + NEW + "\n")
            (repo / "d.bin").write_bytes(b"\0" + OLD.encode())
            (repo / "e.json").write_text('{"blob_href":"https://' + OLD + 'dart/blob/x"}\n')
            (repo / "untracked.txt").write_text(OLD + "\n")
            subprocess.run(["git", "add", "a.sh", "b.dart", "c.md", "d.bin", "e.json"], cwd=repo, env=env, check=True)
            allowed = (("e.json", '"blob_href":"https://' + OLD, "recorded"), ("gone.txt", OLD, "stale"))
            hits, unused = old_links(repo, allowed, env)
            self.assertEqual([h.split(":", 2)[:2] for h in hits], [["a.sh", "2"], ["b.dart", "1"]])
            self.assertEqual(unused, [allowed[1]])


if __name__ == "__main__":
    sys.exit(0 if unittest.main(argv=[sys.argv[0], "-v"], exit=False).result.wasSuccessful() else 1)
