#!/usr/bin/env bash
set -euo pipefail

cd "${GITHUB_WORKSPACE:-.}"
echo "cwd=$(pwd) head=$(git rev-parse HEAD)"

cleanup() {
  if [ -n "${backup:-}" ] && [ -f "$backup" ]; then
    cp "$backup" "$target"
    rm -f "$backup"
  fi
  (cd rules_flutter && bazel shutdown) >/dev/null 2>&1 || true
}
trap cleanup EXIT

target="rules_flutter/tools/flutter_dev/lib/src/agent_e2e.dart"
backup="$(mktemp)"
cp "$target" "$backup"

echo "=== HEAD (expected green) ==="
(cd rules_flutter && bazel --host_jvm_args=-Xmx1000m test --jobs=3 --local_resources=memory=3500 --test_output=errors //tools/flutter_dev:agent_e2e_test)

echo "=== Red check: restore collectDescendantPids in stopAndVerify ==="
perl -0777 -i -pe '
  s{final PidList tracked = tryCollectDescendantPids\(_process\.pid\);\s*final Set<int> trackedDescendants = tracked\.pids;\s*String\? listError = tracked\.error;}{final Set<int> trackedDescendants = collectDescendantPids(_process.pid);\n    String? listError;}s or die "tracked replacement failed";
  s{final PidList current = tryCollectDescendantPids\(_process\.pid\);}{final PidList current = (\n        pids: collectDescendantPids(_process.pid),\n        error: null,\n      );}s or die "current replacement failed";
' "$target"
diff -u "$backup" "$target" || true

set +e
(cd rules_flutter && bazel --host_jvm_args=-Xmx1000m test --jobs=3 --local_resources=memory=3500 --output_groups=-dart_analyze,-dart_format --test_output=errors //tools/flutter_dev:agent_e2e_test)
red_rc=$?
set -e
echo "red_exit_code=$red_rc"
if [ "$red_rc" -eq 0 ]; then
  echo "ERROR: agent_e2e_test unexpectedly passed with collectDescendantPids restored"
  exit 1
fi
