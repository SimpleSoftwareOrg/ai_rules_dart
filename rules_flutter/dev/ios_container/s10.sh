#!/usr/bin/env bash
# Mac: the app of s9 starts in the simulator and Flutter draws its first frame.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s10
require_mac

APP="$OUT/s9/plain.app"
[ -d "$APP" ] || die "missing $APP; run s9 first with: ./box.sh bash s9.sh"
prove_flutter_app "$APP" dev.rdf.container.plain plain
