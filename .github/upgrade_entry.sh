#!/usr/bin/env bash
# upgrade_entry.sh <base> <head>: fails when a commit in <base>..<head> is marked breaking (`!` in its
# conventional subject, AGENTS.md) and does not add or change an entry in docs/upgrading/unreleased, which
# tells users what to change (README.md there). Each such commit carries its own entry: pull requests land as
# merge commits, so the commit is what the release notes and a later reader see. A commit that corrects or, as
# older ones did, adds an entry in docs/upgrading.md itself passes too. It also fails when <head> adds a title
# to that page with a version that has no tag. The check `PR commit messages` runs it on every pull request.
set -o errexit -o nounset -o pipefail
[ $# = 2 ] || { echo "usage: upgrade_entry.sh <base> <head>" >&2; exit 2; }
entries=docs/upgrading/unreleased
git rev-parse --verify -q "$1^{commit}" > /dev/null && git rev-parse --verify -q "$2^{commit}" > /dev/null \
  || { echo "upgrade_entry: $1 or $2 is not a commit of this checkout" >&2; exit 2; }
# The same subject check_commit_messages.dart reads as breaking: `type!:` or `type(scope)!:`.
breaking='^[a-z]+(\([^)]+\))?!: '
missing=""
commits="$(git log --no-merges --format='%H %s' "$1..$2")"
while IFS=' ' read -r sha subject; do
  [[ "$subject" =~ $breaking ]] || continue
  [ -n "$(git diff-tree --no-commit-id --name-only --diff-filter=AM -r "$sha" -- "$entries/rules_*/*.md" docs/upgrading.md)" ] && continue
  missing="$missing${sha:0:12} $subject"$'\n'
done <<< "$commits"
if [ -n "$missing" ]; then
  echo "Breaking commits that have no entry in $entries:"
  printf '%s' "$missing"
  echo "Add one for each, in the same commit; $entries/README.md has the form."
  exit 1
fi
titles="$(git diff "$1...$2" -- docs/upgrading.md | sed -nE 's/^\+### ([0-9.]+): .*\((rules_[a-z]+)\)$/\2-v\1/p')"
for tag in $titles; do
  git rev-parse --verify -q "refs/tags/$tag" > /dev/null && continue
  echo "docs/upgrading.md has a new entry of $tag, but there is no such tag."
  echo "Until the release an entry is a file: $entries/README.md. Is $tag out? Then run: git fetch --tags"
  exit 1
done
echo "upgrade_entry: every breaking commit has an entry"
