#!/usr/bin/env bash
# scripts/upload_sentry_symbols.sh — post-build CI/shell script (not a `bazel run` target)
set -euo pipefail

: "${SENTRY_AUTH_TOKEN:?Set SENTRY_AUTH_TOKEN in your environment}"
: "${SENTRY_ORG:?Set SENTRY_ORG in your environment}"
: "${SENTRY_PROJECT:?Set SENTRY_PROJECT in your environment}"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

bazel build -c opt --output_groups=debug_info,obfuscation_map //:app_release_symbols
while IFS= read -r path; do
  case "$path" in
    *.symbols) cp "$path" "$STAGE/" ;;
  esac
done < <(bazel cquery -c opt --output=files //:app_release_symbols)

bazel run @rules_dart//dart -- run sentry_dart_plugin \
  --sentry-define="symbols_path=$STAGE" \
  --sentry-define="release=my_app@1.0.0+1"
