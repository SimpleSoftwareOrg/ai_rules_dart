#!/usr/bin/env bash
# Prints the key of the Windows repository cache of dart-ci.yaml: the one key that its single saver
# (dart-windows-repo-cache.yaml) saves and the Windows test shards restore. It changes when an external repository can
# change: a MODULE.bazel or a lock file anywhere under rules_dart, or rules_dart's Bazel version. Computed from the
# git index (blob ids), so a file that a CI step writes later (the shards write .bazelversion files) changes nothing.
#
# The Linux repository cache of mod-tidy (dart-linux-repo-cache.yaml) has the same inputs, under its own prefix.
#
# Usage: windows_repo_cache_key.sh [prefix]   run inside the checkout; prefix: dart-win-repo-v1- (the default) or
#                                             dart-linux-repo-v1-
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
prefix="${1:-dart-win-repo-v1-}"
files="$(git ls-files -s -- ':(glob)rules_dart/**/MODULE.bazel' ':(glob)rules_dart/**/MODULE.bazel.lock' rules_dart/.bazelversion)"
[ -n "$files" ] || { echo "windows_repo_cache_key: no MODULE.bazel under rules_dart" >&2; exit 1; }
if command -v sha256sum > /dev/null; then sum=(sha256sum); else sum=(shasum -a 256); fi
echo "$prefix$(printf '%s\n' "$files" | "${sum[@]}" | cut -c1-64)"
