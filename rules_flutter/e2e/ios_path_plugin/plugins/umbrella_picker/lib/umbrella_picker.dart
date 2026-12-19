import 'package:flutter/services.dart';

/// A plugin of the app's workspace laid out as file_picker's iOS side is.
class UmbrellaPicker {
  static const MethodChannel _channel = MethodChannel('umbrella_picker');

  /// The line of the plugin's Objective-C file.
  static Future<String?> line() => _channel.invokeMethod<String>('line');
}
