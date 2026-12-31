#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s2
require_container

SDK=$(find_sdk) || die "no iPhoneSimulator SDK under $XCODE_APP"
SDK_VERSION=$(sdk_version "$SDK") || die "cannot read the SDK version from $SDK/SDKSettings.json or the SDK folder name"
CLANG=$(command -v clang || true)
[ -n "$CLANG" ] || die "clang is not on PATH"
LLD=$(command -v ld64.lld || true)
[ -n "$LLD" ] || die "ld64.lld is not on PATH"

cat > "$STEP_DIR/main.c" <<'EOF'
int main(void) {
  return 0;
}
EOF

run "$CLANG" -target arm64-apple-ios15.0-simulator -isysroot "$SDK" -c "$STEP_DIR/main.c" -o "$STEP_DIR/main.o"
run "$LLD" -arch arm64 -platform_version ios-simulator 15.0 "$SDK_VERSION" -syslibroot "$SDK" -e _main -lSystem -o "$STEP_DIR/main" "$STEP_DIR/main.o"
is_macho_arm64 "$STEP_DIR/main" || die "output is not an arm64 Mach-O executable"

ok "C compiled with clang and linked with ld64.lld for arm64-apple-ios15.0-simulator (SDK $SDK_VERSION)"
