#!/usr/bin/env bash
# Tests of upgrade_entry.sh in a repository of its own.
set -o errexit -o nounset -o pipefail
# A commit hook in a linked worktree sets these, and git would then act on the real repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/upgrade_entry.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
git init -q .
git() { command git -c user.name=t -c user.email=t@example.invalid "$@"; }
commit() { git add -A && git commit -q -m "$1"; git rev-parse HEAD; }
fails=0
expect() { # expect <name> <exit code> <text in the output> <arguments...>
  local name="$1" want="$2" text="$3" rc=0 out
  shift 3
  out="$(bash "$script" "$@" 2>&1)" || rc=$?
  if [ "$rc" != "$want" ] || [[ "$out" != *"$text"* ]]; then
    echo "FAIL $name: exit $rc, want $want with '$text'; got: $out"; fails=$((fails + 1))
  fi
}
dir=docs/upgrading/unreleased; mkdir -p $dir/rules_dart; echo "# Form" > $dir/README.md; echo 1 > src.txt; base="$(commit "chore: base")"
echo 2 > src.txt; plain="$(commit "feat(ios): a new attribute")"
echo 3 > src.txt; bad="$(commit "feat(ios)!: drop the old attribute")"
expect "no breaking commit" 0 "every breaking commit" "$base" "$plain"
expect "a breaking commit without an entry" 1 "${bad:0:12} feat(ios)!: drop the old attribute" "$base" "$bad"
echo "entry" > $dir/rules_dart/a.md; late="$(commit "docs: the entry, one commit late")"
expect "an entry in a later commit is not the commit's" 1 "${bad:0:12} feat(ios)!: drop" "$base" "$late"
expect "the base holds the breaking commit" 0 "every breaking commit" "$bad" "$late"
echo 4 > src.txt && echo "entry 2" > $dir/rules_dart/b.md; good="$(commit "fix!: rename the flag")"
expect "a breaking commit with its entry" 0 "every breaking commit" "$late" "$good"
echo 5 > src.txt && echo "form" >> $dir/README.md && rm $dir/rules_dart/b.md; noscope="$(commit "refactor!: remove a macro")"
expect "neither the README nor a removal is an entry" 1 "${noscope:0:12} refactor!: remove a macro" "$good" "$noscope"
expect "only the commits without an entry are named" 1 "refactor!" "$late" "$noscope"
out="$(bash "$script" "$late" "$noscope" 2>&1)" || true
[[ "$out" != *"fix!"* ]] || { echo "FAIL the commit with an entry is named: $out"; fails=$((fails + 1)); }
echo 6 > src.txt; fixup="$(commit "fixup! feat(ios)!: drop the old attribute")"
expect "a fixup commit is not breaking itself" 0 "every breaking commit" "$noscope" "$fixup"
echo 7 > src.txt; bang="$(commit "docs: say why it breaks!: nothing")"
expect "a later '!:' is not the marker" 0 "every breaking commit" "$fixup" "$bang"
# A merge commit that brings in a breaking commit with its entry: the merge itself is not judged.
git checkout -q -b side "$bang"
echo 8 > src.txt && echo "entry 3" > $dir/rules_dart/c.md; side="$(commit "feat!: side change")"
git checkout -q - && echo 9 > other.txt && commit "chore: main moves" > /dev/null
git merge -q --no-ff -m "Merge branch 'side'!: x" side; merged="$(git rev-parse HEAD)"
echo "old" > docs/upgrading.md && echo 10 > src.txt; page="$(commit "fix!: an entry on the page")"
expect "an entry on the page itself" 0 "every breaking commit" "$merged" "$page"
expect "a merge of a breaking commit with its entry" 0 "every breaking commit" "$bang" "$merged"
echo "### 1.2.0: New (rules_dart)" >> docs/upgrading.md; early="$(commit "docs: an entry before its release")"
expect "a version that is not out" 1 "rules_dart-v1.2.0, but there is no such tag" "$page" "$early"
expect "a title that the base has" 0 "every breaking commit" "$early" "$early"
git tag rules_flutter-v1.2.0 "$early"
expect "the version of the other module" 1 "rules_dart-v1.2.0, but" "$page" "$early"
git tag rules_dart-v1.2.0 "$early"
expect "a version that is out" 0 "every breaking commit" "$page" "$early"
# `git log` dies: the script does not know the commits, and must not say that all is well.
mkdir bin && printf '#!/bin/sh\n[ "$1" != log ] || kill -9 $$\nPATH="${PATH#*:}" exec git "$@"\n' > bin/git && chmod +x bin/git
PATH="$PWD/bin:$PATH" expect "a git that is killed" 137 "" "$good" "$noscope"
expect "no commit" 2 "not a commit" "$base" nope
expect "one argument" 2 "usage" "$base"
[ "$fails" = 0 ] && echo "upgrade_entry_test: ok"
exit "$((fails > 0))"
