#!/usr/bin/env bash
set -euo pipefail
export JAVA_HOME="${JAVA_HOME_21_X64:-${JAVA_HOME:-}}"
if [ -n "$JAVA_HOME" ]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
echo "KVM=$([ -e /dev/kvm ] && echo yes || echo no)"
[ -d e2e/android_agp8 ] || cd rules_flutter
# Also run the android_model unit tests once on this merged tree.
bazel test //flutter/private/android_model/testing:all //flutter/tests:maven_urls_test //flutter/tests:repo_metadata_test
if [ -e /dev/kvm ]; then
  sudo chmod 666 /dev/kvm || true
  bazel run //tools/e2e_runner -- --workspace=e2e/android_agp8 --bazel=bazel
else
  # No KVM on this runner: run build + all non-emulator checks + stale twin check.
  (cd e2e/android_agp8 && bazel build //... --worker_quit_after_build && bazel test --test_output=errors -- //:all -//:app_test)
  bazel run //tools/e2e_runner -- --workspace=e2e/android_agp8 --bazel=bazel "--command=the release copy of a library changed, which was the same as the debug copy when the pin was written"
  echo "NOTE: //:app_test emulator step skipped (no /dev/kvm on runner)"
fi
echo "E2E_AGP8_OK"
