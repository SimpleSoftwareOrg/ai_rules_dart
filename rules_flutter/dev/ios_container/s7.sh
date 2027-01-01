#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s7
require_container

SDK=$(find_sdk) || die "no iPhoneSimulator SDK under $XCODE_APP"
SDK_VERSION=$(sdk_version "$SDK") || die "cannot read the SDK version from $SDK/SDKSettings.json or the SDK folder name"
SWIFT_RESOURCE="$XCODE_APP/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift"
[ -d "$SWIFT_RESOURCE" ] || die "Xcode Swift resource directory is missing: $SWIFT_RESOURCE"
[ -d "$SWIFT_RESOURCE/iphonesimulator" ] || die "Xcode iPhoneSimulator Swift modules are missing: $SWIFT_RESOURCE/iphonesimulator"
TOOLCHAIN_DIR=/opt/xtool-darwin
[ -x "$TOOLCHAIN_DIR/bin/OpenAppleMacrosServer" ] || die "xtool macro server is missing: $TOOLCHAIN_DIR/bin/OpenAppleMacrosServer"
LLD=$(command -v ld64.lld || true)
[ -n "$LLD" ] || die "ld64.lld is not on PATH"
CLANG=$(command -v clang || true)
[ -n "$CLANG" ] || die "clang is not on PATH"
LIPO=$(command -v lipo || true)
[ -n "$LIPO" ] || die "lipo is not on PATH"

run bash "$KIT/flutter_payload.sh"
# shellcheck source=/dev/null
. "$STEP_DIR/payload.env"

for path in "$KERNEL_DILL" "$VM_SNAPSHOT" "$ISOLATE_SNAPSHOT"; do
  [ -f "$path" ] || die "missing payload file: $path"
done
[ -d "$ASSETS_DIR" ] || die "missing payload assets: $ASSETS_DIR"
[ -d "$FLUTTER_SIM_FRAMEWORK" ] || die "missing Flutter simulator framework: $FLUTTER_SIM_FRAMEWORK"

APP="$STEP_DIR/Runner.app"
rm -rf "$APP"
mkdir -p "$APP/Frameworks"
write_s7_info_plist > "$APP/Info.plist"
printf 'APPL????' > "$APP/PkgInfo"

cp -R "$FLUTTER_SIM_FRAMEWORK" "$APP/Frameworks/Flutter.framework"
FLUTTER_BIN="$APP/Frameworks/Flutter.framework/Flutter"
if [ -f "$FLUTTER_BIN" ]; then
  if "$LIPO" -thin arm64 "$FLUTTER_BIN" -output "$FLUTTER_BIN.thin" >/dev/null 2>&1; then
    mv "$FLUTTER_BIN.thin" "$FLUTTER_BIN"
  else
    rm -f "$FLUTTER_BIN.thin"
  fi
  chmod 0755 "$FLUTTER_BIN"
fi

APP_FRAMEWORK="$APP/Frameworks/App.framework"
mkdir -p "$APP_FRAMEWORK/flutter_assets"
write_app_framework_plist > "$APP_FRAMEWORK/Info.plist"
cp -R "$ASSETS_DIR"/. "$APP_FRAMEWORK/flutter_assets/"
cp "$KERNEL_DILL" "$APP_FRAMEWORK/flutter_assets/kernel_blob.bin"
cp "$VM_SNAPSHOT" "$APP_FRAMEWORK/flutter_assets/vm_snapshot_data"
cp "$ISOLATE_SNAPSHOT" "$APP_FRAMEWORK/flutter_assets/isolate_snapshot_data"
# Bazel's folders are read-only: simctl cannot install such a copy, and the next run cannot delete it.
chmod -R u+w "$APP"

cat > "$STEP_DIR/stub.c" <<'EOF'
__attribute__((visibility("default"))) int flutter_app_stub(void) {
  return 0;
}
EOF
run "$CLANG" -target arm64-apple-ios15.0-simulator -isysroot "$SDK" -c "$STEP_DIR/stub.c" -o "$STEP_DIR/stub.o"
run "$LLD" -arch arm64 -platform_version ios-simulator 15.0 "$SDK_VERSION" -syslibroot "$SDK" -dylib -install_name "@rpath/App.framework/App" -lSystem -o "$APP_FRAMEWORK/App" "$STEP_DIR/stub.o"

cat > "$STEP_DIR/Runner.swift" <<'EOF'
import UIKit
import Flutter

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: windowScene)
    let controller = FlutterViewController(project: nil, nibName: nil, bundle: nil)
    controller.setFlutterViewDidRenderCallback {
      if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
        try? "first-frame\n".write(
          to: dir.appendingPathComponent("first-frame.txt"),
          atomically: true,
          encoding: .utf8
        )
      }
    }
    window.rootViewController = controller
    self.window = window
    window.makeKeyAndVisible()
  }
}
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
  -parse-as-library \
  -module-name Runner \
  -F "$APP/Frameworks" \
  -framework Flutter \
  -framework UIKit \
  -framework Foundation \
  -Xlinker -rpath -Xlinker @executable_path/Frameworks \
  -o "$APP/Runner" \
  "$STEP_DIR/Runner.swift"

run xtool _emulate codesign --force --sign=- "$APP/Frameworks/Flutter.framework"
run xtool _emulate codesign --force --sign=- "$APP_FRAMEWORK"
run xtool _emulate codesign --force --sign=- "$APP"
check_flutter_bundle "$APP" || die "bundle check: $BUNDLE_ERR"

ok "Runner.app: Flutter debug framework, Bazel kernel and assets, no storyboard, ad hoc signed (SDK $SDK_VERSION)"
