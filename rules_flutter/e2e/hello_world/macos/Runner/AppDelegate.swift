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
    super.applicationDidFinishLaunching(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
