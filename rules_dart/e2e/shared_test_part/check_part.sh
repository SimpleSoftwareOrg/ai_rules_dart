#!/usr/bin/env bash
# The tests that reach the shared cycle (directly or through a small wrapper)
# write a regular `<name>.part_ref` manifest naming the shared `.part.dill`
# staged in runfiles, with no `<name>.part` symlink. Tests that do not reach it
# get an empty `<name>.part_ref` file and keep their whole program.
set -euo pipefail
runfiles="${RUNFILES_DIR:-$0.runfiles}"
root="$runfiles/_main"
cd "$root"

size() { wc -c <"$1" | tr -d ' '; }
dill_of() { find "$1.precompiled" -name '*.vm.app.dill' | head -n 1; }
real_file() {
	local p="$1"
	if [ -L "$p" ]; then
		readlink "$p"
	else
		echo "$p"
	fi
}

shared_big=""
for name in fit_plain fit_base_name fit_wrap fit_diamond; do
	dill="$(dill_of "$name")"
	test -n "$dill" || { echo "FAIL: missing .vm.app.dill for $name"; exit 1; }
	test ! -e "$name.part" || { echo "FAIL: legacy $name.part must not exist"; exit 1; }
	test -f "$name.part_ref" || { echo "FAIL: missing $name.part_ref"; exit 1; }
	ref_target="$(real_file "$name.part_ref")"
	test ! -L "$ref_target" || { echo "FAIL: $ref_target must be a regular file, not a symlink"; exit 1; }
	ref="$(tr -d '\r\n' <"$name.part_ref")"
	test -n "$ref" || { echo "FAIL: $name.part_ref is empty"; exit 1; }
	part_path="$runfiles/$ref"
	test -f "$part_path" || { echo "FAIL: referenced part $ref not in runfiles"; exit 1; }
	part_target="$(real_file "$part_path")"
	test ! -L "$part_target" || { echo "FAIL: $part_target must be a regular file, not a symlink"; exit 1; }
	dill_sz="$(size "$dill")"
	part_sz="$(size "$part_path")"
	echo "$name: dill=$dill_sz part=$part_sz ref=$ref"
	test "$dill_sz" -lt "$part_sz" || { echo "FAIL: $name dill ($dill_sz) not < part ($part_sz)"; exit 1; }
	if [ "$name" != "fit_base_name" ]; then
		if [ -z "$shared_big" ]; then
			shared_big="$part_target"
		else
			test "$part_target" = "$shared_big" || { echo "FAIL: $name part ($part_target) != $shared_big"; exit 1; }
		fi
	fi
done
for name in leaf_test leaf_wrap_test; do
	dill="$(dill_of "$name")"
	test -n "$dill" || { echo "FAIL: missing .vm.app.dill for $name"; exit 1; }
	test ! -e "$name.part" || { echo "FAIL: legacy $name.part must not exist"; exit 1; }
	test -f "$name.part_ref" || { echo "FAIL: missing $name.part_ref"; exit 1; }
	ref_target="$(real_file "$name.part_ref")"
	test ! -L "$ref_target" || { echo "FAIL: $ref_target must be a regular file, not a symlink"; exit 1; }
	ref_sz="$(size "$name.part_ref")"
	echo "$name: part_ref=$ref_sz"
	test "$ref_sz" = 0 || { echo "FAIL: $name part_ref ($ref_sz) != 0"; exit 1; }
done
