#!/usr/bin/env bash
# Deletes main's older entries of one cache once its new entry is saved, so that old entries do not hold the
# repository's 10 GB of caches until GitHub evicts them.
#
# Usage: REPO=owner/name KEY=<the key just saved> GH_TOKEN=... repo_cache_prune.sh <key prefix>
#
# Deletes only entries on refs/heads/main whose key starts with the prefix and is not KEY, and only when KEY itself
# is listed on main: when the save did not happen, the older entries are what the shards still restore.
set -euo pipefail
prefix="${1:?usage: repo_cache_prune.sh <key prefix>}"
: "${REPO:?}" "${KEY:?}"
case "$KEY" in "$prefix"*) ;; *) echo "::error::the key $KEY does not start with $prefix"; exit 2 ;; esac
list="$(gh api "repos/$REPO/actions/caches?key=$prefix&ref=refs/heads/main&per_page=100" \
  --jq '.actions_caches[] | select(.ref == "refs/heads/main") | "\(.id) \(.size_in_bytes) \(.key)"')"
mine="$(awk -v k="$KEY" '$3 == k' <<< "$list")"
if [ -z "$mine" ]; then
  echo "::warning::the entry $KEY was not saved on main; nothing deleted"
  exit 0
fi
echo "saved: $KEY, $(awk '{printf "%d MiB", $2 / 1048576}' <<< "$mine")"
awk -v k="$KEY" -v p="$prefix" 'index($3, p) == 1 && $3 != k {print $1, $3}' <<< "$list" | while read -r id key; do
  gh api -X DELETE "repos/$REPO/actions/caches/$id" > /dev/null && echo "deleted $key" || echo "::warning::could not delete $key"
done
