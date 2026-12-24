import Flutter
import UIKit

/// Belongs to no actor, like the functions apps give to `setPluginRegistrantCallback` of a
/// background plugin: the registrant must take the call.
nonisolated func registerPlugins(registry: FlutterPluginRegistry) {
  GeneratedPluginRegistrant.register(with: registry)
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    registerPlugins(registry: engineBridge.pluginRegistry)
  }
}
