#!/usr/bin/env bash
# The tests that reach the shared cycle (directly or through a small wrapper)
# link to its part, which holds more than their own kernel. Tests that do not
# reach it get an empty file.
set -euo pipefail
root="${RUNFILES_DIR:-$0.runfiles}/_main"
cd "$root"

size() { wc -c <"$1" | tr -d ' '; }
dill_of() { find "$1.precompiled" -name '*.vm.app.dill' | head -n 1; }

for name in fit_plain fit_base_name fit_wrap fit_diamond; do
	dill="$(dill_of "$name")"
	test -n "$dill" || { echo "FAIL: missing .vm.app.dill for $name"; exit 1; }
	target="$(readlink "$name.part")"
	test -L "$target" || { echo "FAIL: $target is not a symlink"; exit 1; }
	dill_sz="$(size "$dill")"
	part_sz="$(size "$name.part")"
	echo "$name: dill=$dill_sz part=$part_sz"
	test "$dill_sz" -lt "$part_sz" || { echo "FAIL: $name dill ($dill_sz) not < part ($part_sz)"; exit 1; }
done
for name in leaf_test leaf_wrap_test; do
	dill="$(dill_of "$name")"
	test -n "$dill" || { echo "FAIL: missing .vm.app.dill for $name"; exit 1; }
	target="$(readlink "$name.part")"
	test ! -L "$target" || { echo "FAIL: $target must not be a symlink"; exit 1; }
	part_sz="$(size "$name.part")"
	echo "$name: part=$part_sz"
	test "$part_sz" = 0 || { echo "FAIL: $name part ($part_sz) != 0"; exit 1; }
done
