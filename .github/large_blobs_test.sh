#!/usr/bin/env bash
# Tests of large_blobs.sh in a repository of its own.
set -o errexit -o nounset -o pipefail
# A commit hook in a linked worktree sets these, and git would then act on the real repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/large_blobs.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
git init -q .
commit() { git add -A && git -c user.name=t -c user.email=t@example.invalid commit -q -m "$1"; git rev-parse HEAD; }
fails=0
expect() { # expect <name> <exit code> <text in the output> <arguments...>
  local name="$1" want="$2" text="$3" rc=0 out
  shift 3
  out="$(LARGE_BLOB_LIMIT=1000 bash "$script" "$@" 2>&1)" || rc=$?
  if [ "$rc" != "$want" ] || [[ "$out" != *"$text"* ]]; then
    echo "FAIL $name: exit $rc, want $want with '$text'; got: $out"; fails=$((fails + 1))
  fi
}
head -c 5000 /dev/zero > old.bin; base="$(commit base)"
echo a > "a b.txt"; small="$(commit small)"
head -c 1000 /dev/zero > limit.bin; limit="$(commit limit)"
head -c 1001 /dev/zero > "big file.whl"; big="$(commit big)"
rm "big file.whl"; gone="$(commit gone)"
expect "small files" 0 "none over" "$base" "$small"
expect "a file of the limit" 0 "none over" "$small" "$limit"
expect "a large file" 1 "1001 big file.whl" "$limit" "$big"
expect "a large file a later commit deletes" 1 "1001 big file.whl" "$base" "$gone"
expect "what the base has" 0 "none over" "$big" "$gone"
expect "no commit" 2 "not a commit" "$base" nope
expect "one argument" 2 "usage" "$base"
[ "$fails" = 0 ] && echo "large_blobs_test: ok"
exit "$((fails > 0))"
