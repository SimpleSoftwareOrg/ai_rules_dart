#!/usr/bin/env bash
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT/rules_dart/tools"
bazel run //refresh_locks -- --jobs=4 --expunge --root="$ROOT" \
  rules_dart/e2e/closed_outlines \
  rules_dart/e2e/ide \
  rules_dart/e2e/oldest_sdk \
  rules_dart/e2e/pub_first_lock \
  rules_dart/e2e/pub_git_unpinned_ref \
  rules_dart/e2e/pub_package_unpinned \
  rules_dart/e2e/pub_scc_unpinned_member \
  rules_dart/e2e/pub_spoke_blank_sha \
  rules_dart/e2e/pub_spoke_malformed_sha \
  rules_dart/e2e/shared_test_part \
  rules_flutter/e2e/android_git_plugins \
  rules_flutter/e2e/android_kotlin_plugins \
  rules_flutter/e2e/gazelle \
  rules_flutter/e2e/shared_test_part \
  rules_flutter/e2e/test_group \
  rules_flutter/e2e/test_libs \
  rules_flutter/e2e/version_all
echo "=== git diff --stat ==="
git -C "$ROOT" status --short
