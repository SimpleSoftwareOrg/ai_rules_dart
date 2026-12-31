#!/usr/bin/env bash
set -euo pipefail
export MSYS_NO_PATHCONV=1

ROOT="$(git rev-parse --show-toplevel)"
if [ -d "$ROOT/rules_dart/e2e/shared_test_part" ]; then
  cd "$ROOT/rules_dart/e2e/shared_test_part"
elif [ -d "$ROOT/e2e/shared_test_part" ]; then
  cd "$ROOT/e2e/shared_test_part"
else
  echo "cannot find shared_test_part under $ROOT"
  exit 1
fi
cleanup() {
  bazel shutdown >/dev/null 2>&1 || true
}
trap cleanup EXIT

bazel test --test_output=errors //:fit_plain //:fit_wrap //:leaf_test //:fit_group //:fit_sharded
REF_SAMPLE="$(find bazel-out/ -maxdepth 3 -name fit_plain.part_ref | head -n 1)"
test -n "$REF_SAMPLE" || { echo "FAIL: fit_plain.part_ref not found under bazel-out"; ls -la bazel-out; exit 1; }
BIN="$(dirname "$REF_SAMPLE")"
echo "BIN=$BIN"
for name in fit_plain fit_wrap; do
  test -f "$BIN/$name.part_ref" || { echo "FAIL: missing $BIN/$name.part_ref"; exit 1; }
  test ! -L "$BIN/$name.part_ref" || { echo "FAIL: $BIN/$name.part_ref is a symlink"; exit 1; }
  test ! -e "$BIN/$name.part" || { echo "FAIL: legacy $BIN/$name.part exists"; exit 1; }
  content="$(tr -d '\r\n' <"$BIN/$name.part_ref")"
  test "$content" = "_main/big/big.part.dill" || { echo "FAIL: $name.part_ref=$content"; exit 1; }
  echo "$name.part_ref OK: $content"
done
test -f "$BIN/leaf_test.part_ref" || { echo "FAIL: missing $BIN/leaf_test.part_ref"; exit 1; }
test ! -L "$BIN/leaf_test.part_ref" || { echo "FAIL: $BIN/leaf_test.part_ref is a symlink"; exit 1; }
test ! -s "$BIN/leaf_test.part_ref" || { echo "FAIL: $BIN/leaf_test.part_ref not empty"; exit 1; }
test ! -e "$BIN/leaf_test.part" || { echo "FAIL: legacy $BIN/leaf_test.part exists"; exit 1; }
echo "leaf_test.part_ref OK: empty"
echo "WINDOWS_E2E_OK"
