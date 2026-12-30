#!/usr/bin/env bash
# With `-c dbg` and `-c opt` a test links to the part of its modules, which lie
# in the output folder of a build without `-c`.
set -euo pipefail
cd "$BUILD_WORKSPACE_DIRECTORY"

for mode in dbg opt; do
	for name in fit_plain fit_tracked; do
		parts=(bazel-out/*-"$mode"/bin/"$name".part)
		test "${#parts[@]}" = 1
		test -L "${parts[0]}"
		test -s "${parts[0]}"
		[[ "$(readlink "${parts[0]}")" == *-fastbuild/bin/big/big.app_debug.tracked.flutter.part.dill ]]
	done
done
