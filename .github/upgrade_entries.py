#!/usr/bin/env python3
"""The upgrade entries: one file each until the release, then a part of docs/upgrading.md.

upgrade_entries.py check
    Fails when a file in docs/upgrading/unreleased is not an entry of a module, or when the page
    itself has an unreleased entry. The form is in docs/upgrading/unreleased/README.md.
upgrade_entries.py move MODULE VERSION
    After the release MODULE-vVERSION: moves the entries that the release has to the top of the
    page's breaking changes, sorted by file name. Entries that landed after its tag stay, also
    under a name that the release had. A second run finds nothing to move.

Run it from the repository root (RELEASING.md, "Upgrade entries").
"""

import pathlib
import re
import subprocess
import sys

MODULES = ("rules_dart", "rules_flutter")
PAGE = pathlib.Path("docs/upgrading.md")
UNRELEASED = pathlib.Path("docs/upgrading/unreleased")
TOP = "## Breaking changes\n\n"
PARTS = ("**Who", "**Before", "**What to do")


def problems_of(path):
    """What is wrong with the entry at path, a path below UNRELEASED."""
    if len(path.parts) != 2 or path.parts[0] not in MODULES or path.suffix != ".md":
        return [f"must be <module>/<short-name>.md, with the module {' or '.join(MODULES)}"]
    text = (UNRELEASED / path).read_text(encoding="utf-8")
    title = re.match(r"### (.+)\n", text)
    problems = []
    if not title:
        problems.append("must start with its title: ### <what changed>")
    elif re.search(r"^unreleased\b|^(rules_\w+ )?\d+\.\d|\(rules_\w+\)$", title[1], re.I):
        problems.append("the title names a module or a version: the folder and the release do that")
    if re.search(r"\]\((?!https?://|#)", text):
        problems.append("a link is not a whole address (https://...): the text moves to another folder")
    missing = [part for part in PARTS if f"\n{part}" not in text]
    return problems + [f"has no paragraph that starts with {part}" for part in missing]


def check():
    """Every problem of the entries and the page."""
    problems = []
    for file in sorted(UNRELEASED.rglob("*")):
        path = file.relative_to(UNRELEASED)
        if file.is_file() and path != pathlib.Path("README.md"):
            problems += [f"{file.as_posix()}: {p}" for p in problems_of(path)]
    text = PAGE.read_text(encoding="utf-8")
    for line in re.findall(r"^### Unreleased\b.*", text, re.M | re.I):
        problems.append(f"{PAGE}: an unreleased entry goes to {UNRELEASED}/<module>/: {line}")
    if text.count(TOP) != 1:
        problems.append(f"{PAGE}: must have the heading {TOP.strip()!r} once")
    return problems


def git(*args):
    """The names that git prints with -z."""
    run = subprocess.run(["git", *args], check=True, stdout=subprocess.PIPE)
    return {name.strip("\n") for name in run.stdout.decode().split("\0")} - {""}


def move(module, version):
    """Moves the entries of the release; returns their files."""
    if module not in MODULES or not re.fullmatch(r"\d+\.\d+\.\d+", version):
        sys.exit("usage: upgrade_entries.py move rules_dart|rules_flutter 1.2.3")
    tag = f"refs/tags/{module}-v{version}"
    folder = f"{UNRELEASED.as_posix()}/{module}/"
    released = git("ls-tree", "-r", "-z", "--name-only", tag, "--", folder)
    if subprocess.run(["git", "merge-base", "--is-ancestor", tag, "HEAD"]).returncode:
        sys.exit(f"HEAD does not come after {tag}, or this clone lacks the history: git fetch --unshallow --tags")
    # Each merge as one change of main, so that a shallow clone does as long as it reaches the tag.
    added = ["log", "-m", "--first-parent", "--no-renames", "--diff-filter=A", "--name-only", "-z", "--format="]
    again = git(*added, f"{tag}..HEAD", "--", folder)
    files = [f for f in map(pathlib.Path, sorted(released - again)) if f.is_file()]
    entries = ""
    for file in files:
        title, rest = file.read_text(encoding="utf-8").strip().removeprefix("### ").split("\n", 1)
        entries += f"### {version}: {title} ({module})\n{rest}\n\n"
    page = PAGE.read_text(encoding="utf-8")
    PAGE.write_text(page.replace(TOP, TOP + entries), encoding="utf-8", newline="\n")
    for file in files:
        file.unlink()
    return files


def main(args):
    """Runs one command."""
    problems = check() if args == ["check"] or args[:1] == ["move"] else [__doc__]
    if problems:
        sys.exit("\n".join(problems))
    if args[0] == "move":
        for file in move(*(args[1:] + ["", ""])[:2]):
            print(f"moved {file.as_posix()}")


if __name__ == "__main__":
    main(sys.argv[1:])
