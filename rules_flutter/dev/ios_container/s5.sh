#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
step_init s5
require_container

SDK=$(find_sdk) || die "no iPhoneSimulator SDK under $XCODE_APP"
SWIFT_RESOURCE="$XCODE_APP/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift"
[ -d "$SWIFT_RESOURCE" ] || die "Xcode Swift resource directory is missing: $SWIFT_RESOURCE"
[ -d "$SWIFT_RESOURCE/iphonesimulator" ] || die "Xcode iPhoneSimulator Swift modules are missing: $SWIFT_RESOURCE/iphonesimulator"
TOOLCHAIN_DIR=/opt/xtool-darwin
[ -x "$TOOLCHAIN_DIR/bin/OpenAppleMacrosServer" ] || die "xtool macro server is missing: $TOOLCHAIN_DIR/bin/OpenAppleMacrosServer"
LLD=$(command -v ld64.lld || true)
[ -n "$LLD" ] || die "ld64.lld is not on PATH"

APP="$STEP_DIR/ColorSim.app"
rm -rf "$APP"
mkdir -p "$APP"
write_s5_info_plist > "$APP/Info.plist"
printf 'APPL????' > "$APP/PkgInfo"

cat > "$STEP_DIR/ColorApp.swift" <<'EOF'
import UIKit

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
    window.rootViewController = ColorViewController()
    self.window = window
    window.makeKeyAndVisible()
  }
}

final class ColorViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
      try? "first-frame\n".write(
        to: dir.appendingPathComponent("first-frame.txt"),
        atomically: true,
        encoding: .utf8
      )
    }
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
  -parse-as-library \
  -module-name ColorApp \
  -framework UIKit \
  -framework Foundation \
  -o "$APP/ColorApp" \
  "$STEP_DIR/ColorApp.swift"

run xtool _emulate codesign --force --sign=- "$APP"
check_app_bundle "$APP" ColorApp || die "bundle check: $BUNDLE_ERR"

ok "ColorSim.app: arm64 simulator executable, no storyboard, ad hoc signed"
