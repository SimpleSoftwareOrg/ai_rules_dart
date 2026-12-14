#!/usr/bin/env bash
# Removes an app from a simulator and proves that it is gone: simulator_uninstall.sh <udid> <bundle id>
#
# `simctl install` over an app that is there keeps the old version of every file with the same size and date, the
# executable included, and exits 0 (iOS 27.2), and all files of our .ipa have one date. So an app that an uninstall left
# behind would be tested in place of the new one, and pass. Exit 1 unless the device answered that the app is not there.
# mac_simulator_test.sh tests it.
set -o nounset -o pipefail

udid="${1:?udid}" bundle_id="${2:?bundle id}"
xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1
why=""
for attempt in 1 2 3; do
  [ "$attempt" = 1 ] || sleep "${RETRY_DELAY:-3}"
  said="$(xcrun simctl uninstall "$udid" "$bundle_id" 2>&1)" || why="uninstall: $(tr '\n' ' ' <<<"$said")"
  # Not `get_app_container`: it fails for an app that is gone and for a device that does not answer. An answer without
  # any app is none: iOS has its own.
  apps="$(xcrun simctl listapps "$udid" 2>/dev/null | plutil -convert json -o - - 2>/dev/null | jq -r 'keys[]' 2>/dev/null)" || apps=""
  if [ -z "$apps" ]; then
    why="${why:-the device did not list its apps}"
  elif grep -qxF -- "$bundle_id" <<<"$apps"; then
    why="${why:-it is still there}"
  else
    exit 0
  fi
done
echo "::error::$bundle_id could not be removed from the simulator $udid ($why): an install over it can keep the old app"
exit 1
