import DequeModule
import Flutter
import LocalKit
import SwiftyJSON
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // A package of the app's own project, a pod of its Podfile and a pod of its own directory.
    let numbers = JSON(["deque": Deque([1, 2, 3]).count])
    NSLog("ios_mixed: package %d, local pod %d", numbers["deque"].intValue, localAnswer())
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
