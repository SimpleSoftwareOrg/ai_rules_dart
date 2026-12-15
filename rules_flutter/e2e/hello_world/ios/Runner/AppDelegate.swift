import CoreLocation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let locationManager = CLLocationManager()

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
    // Files of ios/Runner the macro bundles besides code and the catalog (#425). Launch with
    // `-AppleLanguages "(de)"` to see the German texts, and with `-RequestLocation YES` to see
    // the localized permission prompt.
    let bundle = Bundle.main
    NSLog(
      "runner resources: location %@, greeting %@, plural %@, firebase %@, privacy %@",
      bundle.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") as? String ?? "missing",
      NSLocalizedString("greeting", comment: ""),
      String.localizedStringWithFormat(NSLocalizedString("apples", tableName: "Plurals", comment: ""), 2),
      bundle.path(forResource: "GoogleService-Info", ofType: "plist") == nil ? "missing" : "found",
      bundle.path(forResource: "PrivacyInfo", ofType: "xcprivacy") == nil ? "missing" : "found")
    if UserDefaults.standard.bool(forKey: "RequestLocation") {
      locationManager.requestWhenInUseAuthorization()
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
