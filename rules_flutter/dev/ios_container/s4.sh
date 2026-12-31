#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s4
require_container

SDK=$(find_sdk) || die "no iPhoneSimulator SDK under $XCODE_APP"
SWIFT_RESOURCE="$XCODE_APP/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift"
[ -d "$SWIFT_RESOURCE" ] || die "Xcode Swift resource directory is missing: $SWIFT_RESOURCE"
[ -d "$SWIFT_RESOURCE/iphonesimulator" ] || die "Xcode iPhoneSimulator Swift modules are missing: $SWIFT_RESOURCE/iphonesimulator"
TOOLCHAIN_DIR=/opt/xtool-darwin
[ -x "$TOOLCHAIN_DIR/bin/OpenAppleMacrosServer" ] || die "xtool macro server is missing: $TOOLCHAIN_DIR/bin/OpenAppleMacrosServer"
LLD=$(command -v ld64.lld || true)
[ -n "$LLD" ] || die "ld64.lld is not on PATH"

cat > "$STEP_DIR/main.swift" <<'EOF'
import UIKit

let view = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
view.backgroundColor = UIColor.red
print(view.bounds.width)
EOF

run swiftc \
  -target arm64-apple-ios15.0-simulator \
  -sdk "$SDK" \
  -resource-dir "$SWIFT_RESOURCE" \
  -L "$SWIFT_RESOURCE/iphonesimulator" \
  -use-ld=lld \
  -ld-path="$LLD" \
  -Xclang-linker -isysroot -Xclang-linker "$SDK" \
  -Xfrontend -enable-cross-import-overlays \
  -external-plugin-path "$TOOLCHAIN_DIR/plugins#$TOOLCHAIN_DIR/bin/OpenAppleMacrosServer" \
  -Rmodule-loading \
  -framework UIKit \
  -framework Foundation \
  -o "$STEP_DIR/main" \
  "$STEP_DIR/main.swift"

MODULE_REMARK=$(grep -m1 -E 'remark:.*(loading module|swiftinterface|swiftmodule)' "$LOG" || true)
[ -z "$MODULE_REMARK" ] || printf '%s\n' "$MODULE_REMARK"
MODULE_KIND=unknown
if grep -q '\.swiftinterface' "$LOG"; then
  MODULE_KIND=swiftinterface
elif grep -q '\.swiftmodule' "$LOG"; then
  MODULE_KIND=swiftmodule
fi
is_macho_arm64 "$STEP_DIR/main" || die "output is not an arm64 Mach-O executable"

ok "Swift + UIKit compiled and linked for arm64-apple-ios15.0-simulator; module source: $MODULE_KIND"
