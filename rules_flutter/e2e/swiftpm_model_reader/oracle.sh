#!/bin/bash
# Makes `compiled-1.0.tar.gz` and `oracle/<Target>.txt` from `compiled_pkg/`.
#
# The archive is the package `e2e.yaml` builds with rules_apple. Each `oracle/<Target>.txt` lists what
# `xcodebuild` puts in that target's resource bundle for the same package (the iOS simulator, no
# code signature), one relative path per line, sorted. The e2e cases compare their bundles with them.
# Needs macOS with Xcode and its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`).
#
# Usage: oracle.sh   (from anywhere; writes next to this script)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The archive: fixed times and owners, so that its digest depends on the files only.
mkdir "$work/compiled-1.0"
cp -R "$here/compiled_pkg/." "$work/compiled-1.0/"
find "$work/compiled-1.0" -exec touch -t 202001010000 {} +
(cd "$work" && find compiled-1.0 | LC_ALL=C sort > list.txt &&
  COPYFILE_DISABLE=1 tar -cf - --uid 0 --gid 0 --no-recursion -T list.txt | gzip -n > "$here/compiled-1.0.tar.gz")
shasum -a 256 "$here/compiled-1.0.tar.gz"

# The oracle: what xcodebuild builds from the same files.
(cd "$work/compiled-1.0" && xcodebuild -scheme Compiled -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$work/dd" build > "$work/xcodebuild.log" 2>&1) || {
  tail -30 "$work/xcodebuild.log" >&2
  exit 1
}
mkdir -p "$here/oracle"
rm -f "$here"/oracle/*.txt
for bundle in "$work"/dd/Build/Products/Debug-iphonesimulator/Compiled_*.bundle; do
  name="$(basename "$bundle" .bundle)"
  (cd "$bundle" && find . -mindepth 1 -not -path './_CodeSignature' -not -path './_CodeSignature/*' | sed 's|^\./||' | LC_ALL=C sort) > "$here/oracle/${name#Compiled_}.txt"
done
ls "$here/oracle"
