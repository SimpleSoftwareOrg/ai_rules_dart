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
prove_flutter_app "$APP" com.example.flutterbox Runner
