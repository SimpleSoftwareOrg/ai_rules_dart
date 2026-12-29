#!/usr/bin/env bash
# Runs e2e/test_group on the other supported Flutter lines. The entry of a group listens to messages
# of Flutter and checks its bindings: a version that changes them must turn a guard's case red.
#
#   test_group_lines.sh [line ...]    # default: oldest_line other_line
#
# Each line gives its version, its Dart version and its pub lock. BAZEL names another Bazel client.
set -o errexit -o nounset -o pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
bazel="${BAZEL:-bazel}"
[ "$#" -gt 0 ] || set -- oldest_line other_line
copy=e2e/test_group_line
trap 'rm -rf "$copy"' EXIT
failed=""
for line in "$@"; do
  toolchain="$(grep '^flutter\.toolchain(flutter_version = "[0-9.]*")$' "e2e/$line/MODULE.bazel")"
  rm -rf "$copy"
  cp -R e2e/test_group "$copy"
  cp "e2e/$line/pubspec.lock" "$copy/pubspec.lock"
  awk -v toolchain="$toolchain" '$0 == "flutter.pub(" { print toolchain } { print }' \
    e2e/test_group/MODULE.bazel >"$copy/MODULE.bazel"
  grep -qxF "$toolchain" "$copy/MODULE.bazel"
  # The folder's own pubspec allows every line and gives the tests their language version, so it stays as it is.
  # Those of the folders below ask for a newer Dart than the oldest line has.
  sdk="$(grep '^  sdk: ' "e2e/$line/pubspec.yaml")"
  for pubspec in "$copy"/*/pubspec.yaml; do
    awk -v sdk="$sdk" '/^  sdk: / { $0 = sdk } { print }' "$pubspec" >"$copy/pubspec.new"
    mv "$copy/pubspec.new" "$pubspec"
  done
  echo "e2e/test_group with $toolchain"
  .github/scripts/e2e_with_fetch_retry.sh "$bazel" run //tools/e2e_runner -- \
    --workspace="$copy" --bazel="$bazel" || failed="$failed $line"
done
if [ -n "$failed" ]; then
  echo "::error::e2e/test_group failed with the Flutter of:$failed"
  exit 1
fi
