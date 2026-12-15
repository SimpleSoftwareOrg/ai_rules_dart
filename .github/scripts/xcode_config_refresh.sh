#!/usr/bin/env bash
# xcode_config_refresh.sh OUTPUT_BASE...
#
# Bazel writes the Xcode configuration (`local_config_xcode`) once per output base and does not
# look at it again when Xcode changes. On a machine whose output base outlives its jobs (the Mac
# mini), an Xcode update then leaves the old version in it while rules_swift's `system_sdk`
# fetches itself again for the new one, and analysis fails ("configurable attribute ... doesn't
# match", 15 Dec 2026, Xcode 27.2 to 27.3).
#
# For each output base: record `xcode-select -p` and `xcodebuild -version` in it, and when the
# record is missing or differs, stop its Bazel server and delete `local_config_xcode` and its
# marker, so the next build writes it again for the Xcode installed. Run it before the first
# Bazel command of a job, in a Bazel workspace (a running server is stopped from there).
set -euo pipefail

repo=bazel_tools+xcode_configure_extension+local_config_xcode
record_name=aird-xcode-version.txt

if ! now="$({ xcode-select -p && xcodebuild -version; } 2>&1)"; then
  echo "::warning::could not read the Xcode version, left the output bases alone: $now"
  exit 0
fi
echo "Xcode: $(echo "$now" | tr '\n' ' ')"

for base in "$@"; do
  [ -d "$base/external" ] || { echo "$base: no external repositories, nothing to do"; continue; }
  record="$base/$record_name"
  if [ -f "$record" ] && [ "$(cat "$record")" = "$now" ]; then
    echo "$base: Xcode unchanged"
    continue
  fi
  echo "$base: Xcode changed (was: $(tr "\n" " " 2>/dev/null < "$record" || echo "not recorded")), configuring it again"
  pid_file="$base/server/server.pid.txt"
  if [ -f "$pid_file" ] && kill -0 "$(cat "$pid_file")" 2>/dev/null; then
    bazel --output_base="$base" shutdown
  fi
  rm -rf "$base/external/$repo" "$base/external/@$repo.marker"
  printf '%s\n' "$now" > "$record"
done
