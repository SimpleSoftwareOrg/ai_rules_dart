#!/usr/bin/env bash
# Compares the example workflow in rules_flutter/docs/android-model.md (`## Keep the pin fresh`)
# against the checked-in workflow in rules_flutter/e2e/android_example/.github/workflows/refresh-android-pin.yml.
# A pre-commit hook (CI's file scope keeps Markdown out of Bazel targets); offline, under a second.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
module="$(cd "$here/../../../.." && pwd)"
doc="$module/docs/android-model.md"
workflow="$module/e2e/android_example/.github/workflows/refresh-android-pin.yml"

if [ ! -f "$workflow" ]; then
  echo "FAIL: missing workflow file $workflow" >&2
  exit 1
fi

doc_block="$(
  awk '
    /^## Keep the pin fresh$/ { in_sec = 1; next }
    in_sec && /^## / { exit }
    in_sec && /^```yaml$/ && !found { in_yaml = 1; found = 1; next }
    in_yaml && /^```$/ { in_yaml = 0; next }
    in_yaml { print }
  ' "$doc"
)"

if [ -z "$doc_block" ]; then
  echo "FAIL: $doc has no yaml block under ## Keep the pin fresh" >&2
  exit 1
fi

if ! diff -u "$workflow" <(printf '%s\n' "$doc_block"); then
  echo "FAIL: the workflow block in docs/android-model.md differs from e2e/android_example/.github/workflows/refresh-android-pin.yml" >&2
  exit 1
fi

echo "android_pin_workflow_doc_test: docs/android-model.md matches refresh-android-pin.yml"
