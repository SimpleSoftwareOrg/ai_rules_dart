#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s1
require_container

if [ ! -d "$XCODE_APP/Contents/Developer" ]; then
  die "Xcode is not visible at $XCODE_APP. $MOUNTS_CURE"
fi
SDK=$(find_sdk) || die "no iPhoneSimulator SDK under $XCODE_APP. $MOUNTS_CURE"
[ -f "$SDK/SDKSettings.plist" ] || [ -f "$SDK/SDKSettings.json" ] || die "SDK has no SDKSettings.json or SDKSettings.plist: $SDK"

run xtool xcode status
grep -q 'iPhoneSimulator' "$LOG" || die "xtool xcode status did not list an iPhoneSimulator SDK. $MOUNTS_CURE"

ok "iPhoneSimulator SDK $(basename "$SDK")"
