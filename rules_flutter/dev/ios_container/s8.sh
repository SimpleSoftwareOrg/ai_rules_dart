#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s8
require_mac

APP="$OUT/s7/Runner.app"
[ -d "$APP" ] || die "missing $APP; run s7 first with: ./box.sh bash s7.sh"
DEV=$(sim_find_device) || die "no iPhone simulator device; install a runtime with: xcodebuild -downloadPlatform iOS"
sim_boot "$DEV" || die "could not boot simulator $DEV"

xcrun simctl uninstall "$DEV" com.example.flutterbox >>"$LOG" 2>&1 || true
run xcrun simctl install "$DEV" "$APP"
DATA=$(xcrun simctl get_app_container "$DEV" com.example.flutterbox data 2>>"$LOG") || die "cannot locate the app data container"
MARKER="$DATA/Documents/first-frame.txt"
[ ! -e "$MARKER" ] || die "stale marker exists before launch: $MARKER"
xcrun simctl terminate "$DEV" com.example.flutterbox >>"$LOG" 2>&1 || true
run xcrun simctl launch "$DEV" com.example.flutterbox

i=0
while [ ! -f "$MARKER" ] && [ "$i" -lt 150 ]; do
  i=$((i + 1))
  sleep 0.2
done
if [ ! -f "$MARKER" ]; then
  xcrun simctl spawn "$DEV" log show --last 2m --style compact --predicate 'process == "Runner"' > "$STEP_DIR/simulator.log" 2>&1 || true
  die "Flutter did not report its first rendered frame (no $MARKER)"
fi

PNG="$STEP_DIR/screenshot.png"
run xcrun simctl io "$DEV" screenshot "$PNG"
[ -s "$PNG" ] || die "screenshot is empty; picture: $PNG"
rc=0
png_has_contrast "$PNG" "$STEP_DIR/sample" || rc=$?
if [ "$rc" -eq 1 ]; then
  die "screenshot is one flat colour of an empty window; picture: $PNG"
elif [ "$rc" -ne 0 ]; then
  die "could not sample screenshot points; picture: $PNG"
fi
DIMS=$(sips -g pixelWidth -g pixelHeight "$PNG" 2>>"$LOG" | tr '\n' ' ')

ok "com.example.flutterbox started on $DEV; Flutter reported its first frame; picture has contrast; $DIMS"
