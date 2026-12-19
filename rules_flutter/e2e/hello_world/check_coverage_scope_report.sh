#!/usr/bin/env bash
# Verifies `bazel coverage //:hello_coverage_scope_test` coverage scoping:
# - With default `--instrument_test_targets=false` and only external deps, the
#   test file itself is omitted and no Flutter framework scripts appear.
# - With `--instrument_test_targets=true`, the report emits the exact
#   workspace-relative `SF:hello_test.dart` path (not `org-dartlang-app:///`)
#   and carries no Flutter framework or external scripts.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
read -r -a bazel_cmd <<< "${BAZEL:-bazel}"

"${bazel_cmd[@]}" coverage //:hello_coverage_scope_test --test_output=errors
default_report="$("${bazel_cmd[@]}" info bazel-testlogs)/hello_coverage_scope_test/coverage.dat"

if [[ ! -f "$default_report" ]]; then
  echo "FAIL: missing coverage report at $default_report" >&2
  exit 1
fi
if grep -q '^SF:.*hello_test\.dart$' "$default_report"; then
  echo "FAIL: default --instrument_test_targets=false unexpectedly instrumented hello_test.dart" >&2
  exit 1
fi
if grep -E '^SF:(package:(flutter|flutter_test|sky_engine|test_api)/|org-dartlang-app:|external/|.*/flutter/packages/)' "$default_report"; then
  echo "FAIL: default report names unexpected framework/URI/external scripts (listed above)" >&2
  exit 1
fi

"${bazel_cmd[@]}" coverage //:hello_coverage_scope_test --instrument_test_targets=true --test_output=errors
report="$("${bazel_cmd[@]}" info bazel-testlogs)/hello_coverage_scope_test/coverage.dat"

if [[ ! -s "$report" ]]; then
  echo "FAIL: no coverage report at $report" >&2
  exit 1
fi
if ! grep -qx 'SF:hello_test\.dart' "$report"; then
  echo "FAIL: report does not emit exact workspace path SF:hello_test.dart" >&2
  cat "$report" >&2
  exit 1
fi
if [[ ! -f "hello_test.dart" ]]; then
  echo "FAIL: expected workspace file hello_test.dart does not exist" >&2
  exit 1
fi
if [[ "$(grep -c '^end_of_record$' "$report")" -lt 1 ]]; then
  echo "FAIL: report holds no record" >&2
  exit 1
fi
if grep -E '^SF:(package:(flutter|flutter_test|sky_engine|test_api)/|org-dartlang-app:|external/|.*/flutter/packages/)' "$report"; then
  echo "FAIL: report names Flutter framework, raw URI, or external scripts (listed above)" >&2
  exit 1
fi
echo "OK: coverage report emits workspace paths and obeys test-target scope"
