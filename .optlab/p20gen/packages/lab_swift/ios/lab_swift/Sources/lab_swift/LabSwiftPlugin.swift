import Flutter
import UIKit

public class LabSwiftPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "lab_swift", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(LabSwiftPlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getPlatformVersion":
            result("iOS " + UIDevice.current.systemVersion + LabHelpers.suffix())
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}
