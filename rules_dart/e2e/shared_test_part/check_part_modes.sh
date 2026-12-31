#!/usr/bin/env bash
# With `-c dbg` and `-c opt`, reaching tests emit a regular `.part_ref` manifest
# naming `_main/big/big.part.dill` and leaf tests emit an empty `.part_ref`,
# with zero `.part` symlinks in any output folder.
set -euo pipefail
cd "$BUILD_WORKSPACE_DIRECTORY"

for mode in dbg opt; do
	shopt -s nullglob
	legacy=(bazel-out/*-"$mode"*/bin/*.part)
	test "${#legacy[@]}" = 0 || { echo "FAIL: found legacy .part in $mode: ${legacy[*]}"; exit 1; }
	fit_refs=(bazel-out/*-"$mode"*/bin/fit_plain.part_ref)
	test "${#fit_refs[@]}" -ge 1 || { echo "FAIL: missing fit_plain.part_ref in $mode"; exit 1; }
	for ref in "${fit_refs[@]}"; do
		test -f "$ref" && test ! -L "$ref" || { echo "FAIL: $ref must be a regular file"; exit 1; }
		test "$(tr -d '\r\n' <"$ref")" = "_main/big/big.part.dill" || { echo "FAIL: unexpected ref in $ref"; exit 1; }
	done
	leaf_refs=(bazel-out/*-"$mode"*/bin/leaf_test.part_ref)
	test "${#leaf_refs[@]}" -ge 1 || { echo "FAIL: missing leaf_test.part_ref in $mode"; exit 1; }
	for ref in "${leaf_refs[@]}"; do
		test -f "$ref" && test ! -L "$ref" || { echo "FAIL: $ref must be a regular file"; exit 1; }
		test ! -s "$ref" || { echo "FAIL: $ref must be empty"; exit 1; }
	done
done
