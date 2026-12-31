#!/usr/bin/env bash
set -euo pipefail
export MSYS_NO_PATHCONV=1

if [ -d e2e/shared_test_part ]; then
  cd e2e/shared_test_part
elif [ -d rules_dart/e2e/shared_test_part ]; then
  cd rules_dart/e2e/shared_test_part
else
  echo "cannot find e2e/shared_test_part from $(pwd)"
  ls -la
  exit 1
fi
cleanup() {
  bazel shutdown >/dev/null 2>&1 || true
}
trap cleanup EXIT

bazel test --test_output=errors //:fit_plain //:fit_wrap //:leaf_test //:fit_group //:fit_sharded
BIN="$(bazel info bazel-bin)"
for name in fit_plain fit_wrap; do
  test -f "$BIN/$name.part_ref"
  test ! -L "$BIN/$name.part_ref"
  test ! -e "$BIN/$name.part"
  content="$(tr -d '\r\n' <"$BIN/$name.part_ref")"
  test "$content" = "_main/big/big.part.dill" || { echo "FAIL: $name.part_ref=$content"; exit 1; }
  echo "$name.part_ref OK: $content"
done
test -f "$BIN/leaf_test.part_ref"
test ! -L "$BIN/leaf_test.part_ref"
test ! -s "$BIN/leaf_test.part_ref"
test ! -e "$BIN/leaf_test.part"
echo "leaf_test.part_ref OK: empty"
echo "WINDOWS_E2E_OK"
