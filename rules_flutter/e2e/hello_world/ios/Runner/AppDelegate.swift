import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Sets of ios/Runner/Assets.xcassets other than the icon: the macro compiles the whole
    // catalog into Assets.car, as Xcode does (#423). `verify_asset_catalog_test` checks the
    // compiled catalog; this line shows a launch finds both by name.
    NSLog(
      "asset catalog: BrandColor %@, BrandBadge %@",
      UIColor(named: "BrandColor") == nil ? "missing" : "found",
      UIImage(named: "BrandBadge") == nil ? "missing" : "found")
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
