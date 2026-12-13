#!/usr/bin/env bash
# large_blobs.sh <base> <head>: fails when a commit in <base>..<head> adds a file of more than
# LARGE_BLOB_LIMIT bytes (default 1 MiB), also when a later commit takes it out again: pull
# requests land as merge commits, so every blob of the branch stays in the repository for good.
# The check `PR commit messages` runs it on every pull request. (#285 had 31 MB of downloaded
# Python wheels in a test fixture; the largest file of the repository then had 0.7 MB.)
set -o errexit -o nounset -o pipefail
[ $# = 2 ] || { echo "usage: large_blobs.sh <base> <head>" >&2; exit 2; }
limit="${LARGE_BLOB_LIMIT:-1048576}"
git rev-parse --verify -q "$1^{commit}" > /dev/null && git rev-parse --verify -q "$2^{commit}" > /dev/null \
  || { echo "large_blobs: $1 or $2 is not a commit of this checkout" >&2; exit 2; }
# `<type> <size> <path>` of every object that the range adds.
found="$(git rev-list --objects "$1..$2" \
  | git cat-file --batch-check='%(objecttype) %(objectsize) %(rest)' \
  | awk -v limit="$limit" '$1 == "blob" && $2 > limit { $1 = ""; print }' | sort -rn)"
if [ -n "$found" ]; then
  echo "Files over $limit bytes in the commits of this pull request (bytes, path):"
  echo "$found"
  echo "Deleting them in a new commit is not enough: rewrite the branch without them (git push --force-with-lease)."
  exit 1
fi
echo "large_blobs: none over $limit bytes"
