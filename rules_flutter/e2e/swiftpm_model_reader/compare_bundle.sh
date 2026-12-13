#!/bin/bash
# Compares the resource bundle of one target in an application built by Bazel with what `xcodebuild`
# puts in the bundle of the same package (`oracle/<Target>.txt`, made by `oracle.sh`).
#
# Usage: compare_bundle.sh <oracle directory> <Target> <app.ipa>
# Prints `<Target>: same as xcodebuild` and exits 0, or prints the difference and exits 1.
set -euo pipefail

oracle="$1"
target="$2"
ipa="$3"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
unzip -q "$ipa" -d "$work"
bundle="$(echo "$work"/Payload/*.app)/Compiled_${target}.bundle"
if [[ ! -d "$bundle" ]]; then
  echo "$target: the application has no Compiled_${target}.bundle"
  exit 1
fi
(cd "$bundle" && find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort) > "$work/actual.txt"
if diff -u "$oracle/${target}.txt" "$work/actual.txt"; then
  echo "$target: same as xcodebuild"
else
  echo "$target: differs from xcodebuild (- is what xcodebuild makes, + what the build makes)"
  exit 1
fi
