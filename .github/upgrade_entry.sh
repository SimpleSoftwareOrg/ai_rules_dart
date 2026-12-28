#!/usr/bin/env bash
# upgrade_entry.sh <base> <head>: fails when a commit in <base>..<head> is marked breaking (`!` in its
# conventional subject, AGENTS.md) and does not change docs/upgrading.md, the page that tells users what to
# change after each breaking change. Each such commit carries its own entry: pull requests land as merge
# commits, so the commit is what the release notes and a later reader see. The check `PR commit messages`
# runs it on every pull request.
set -o errexit -o nounset -o pipefail
[ $# = 2 ] || { echo "usage: upgrade_entry.sh <base> <head>" >&2; exit 2; }
page=docs/upgrading.md
git rev-parse --verify -q "$1^{commit}" > /dev/null && git rev-parse --verify -q "$2^{commit}" > /dev/null \
  || { echo "upgrade_entry: $1 or $2 is not a commit of this checkout" >&2; exit 2; }
# The same subject check_commit_messages.dart reads as breaking: `type!:` or `type(scope)!:`.
breaking='^[a-z]+(\([^)]+\))?!: '
missing=""
commits="$(git log --no-merges --format='%H %s' "$1..$2")"
while IFS=' ' read -r sha subject; do
  [[ "$subject" =~ $breaking ]] || continue
  [ -n "$(git diff-tree --no-commit-id --name-only -r "$sha" -- "$page")" ] && continue
  missing="$missing${sha:0:12} $subject"$'\n'
done <<< "$commits"
if [ -n "$missing" ]; then
  echo "Breaking commits that do not change $page:"
  printf '%s' "$missing"
  echo "Add an entry for each to $page, in the same commit (see \"Writing an entry\" there):"
  echo "who is affected, before and after as code, and a buildozer command when one exists."
  exit 1
fi
echo "upgrade_entry: every breaking commit has an entry in $page"
