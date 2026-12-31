#!/usr/bin/env bash
# Mac: the app of s11 starts in the simulator and Flutter draws its first frame.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s12
require_mac

APP="$OUT/s11/pods.app"
[ -d "$APP" ] || die "missing $APP; run s11 first with: ./box.sh bash s11.sh"
prove_flutter_app "$APP" dev.rdf.container.pods pods
