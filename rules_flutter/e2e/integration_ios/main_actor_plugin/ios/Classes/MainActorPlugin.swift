import Flutter

/// Declares `register(with:)` on the main actor, as `app_settings` does.
public class MainActorPlugin: NSObject, FlutterPlugin {
  @MainActor public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "rules_flutter/main_actor", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(MainActorPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    result(call.method == "answer" ? "registered on the main actor" : FlutterMethodNotImplemented)
  }
}
