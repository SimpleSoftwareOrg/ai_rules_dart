#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s6
require_mac

APP="$OUT/s5/ColorSim.app"
[ -d "$APP" ] || die "missing $APP; run s5 first with: ./box.sh bash s5.sh"
DEV=$(sim_find_device) || die "no iPhone simulator device; install a runtime with: xcodebuild -downloadPlatform iOS"
sim_boot "$DEV" || die "could not boot simulator $DEV"

xcrun simctl uninstall "$DEV" com.example.colorsim >>"$LOG" 2>&1 || true
run xcrun simctl install "$DEV" "$APP"
DATA=$(xcrun simctl get_app_container "$DEV" com.example.colorsim data 2>>"$LOG") || die "cannot locate the app data container"
MARKER="$DATA/Documents/first-frame.txt"
[ ! -e "$MARKER" ] || die "stale marker exists before launch: $MARKER"
xcrun simctl terminate "$DEV" com.example.colorsim >>"$LOG" 2>&1 || true
run xcrun simctl launch "$DEV" com.example.colorsim

i=0
while [ ! -f "$MARKER" ] && [ "$i" -lt 100 ]; do
  i=$((i + 1))
  sleep 0.2
done
[ -f "$MARKER" ] || die "ColorSim did not show its first view (no $MARKER)"

PNG="$STEP_DIR/screenshot.png"
run xcrun simctl io "$DEV" screenshot "$PNG"
RGB=$(sample_png_center "$PNG" "$STEP_DIR/sample") || die "could not sample the screenshot; picture: $PNG"
# shellcheck disable=SC2086
set -- $RGB
R=$1
G=$2
B=$3
if [ "$R" -lt 200 ] || [ "$G" -gt 80 ] || [ "$B" -gt 80 ]; then
  die "screenshot centre is rgb($R,$G,$B), expected red; picture: $PNG"
fi

ok "com.example.colorsim started on $DEV; screenshot centre rgb($R,$G,$B)"
