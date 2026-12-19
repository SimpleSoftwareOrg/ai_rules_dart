import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // Sets of macos/Runner/Assets.xcassets other than the icon: the macro compiles the whole
  // catalog into Assets.car, as Xcode does (#423). `verify_asset_catalog_test` checks the
  // compiled catalog; this line shows a launch finds both by name.
  override func applicationDidFinishLaunching(_ notification: Notification) {
    NSLog(
      "asset catalog: BrandColor %@, BrandBadge %@",
      NSColor(named: "BrandColor") == nil ? "missing" : "found",
      NSImage(named: "BrandBadge") == nil ? "missing" : "found")
    // Files of macos/Runner the macro bundles besides code and the catalog (#425). Launch with
    // `-AppleLanguages "(de)"` to see the German texts.
    let bundle = Bundle.main
    NSLog(
      "runner resources: location %@, greeting %@, plural %@, firebase %@, privacy %@",
      bundle.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") as? String ?? "missing",
      NSLocalizedString("greeting", comment: ""),
      String.localizedStringWithFormat(NSLocalizedString("apples", tableName: "Plurals", comment: ""), 2),
      bundle.path(forResource: "GoogleService-Info", ofType: "plist") == nil ? "missing" : "found",
      bundle.path(forResource: "PrivacyInfo", ofType: "xcprivacy") == nil ? "missing" : "found")
    super.applicationDidFinishLaunching(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
