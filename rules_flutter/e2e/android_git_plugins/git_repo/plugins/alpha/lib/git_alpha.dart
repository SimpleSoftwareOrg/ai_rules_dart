import 'package:flutter/services.dart';

/// Alpha plugin loaded from a git repository subdirectory.
class GitAlpha {
  static const MethodChannel _channel = MethodChannel('dev.rdf.git_alpha');

  /// Returns a label from the Android platform side.
  static Future<String?> label() => _channel.invokeMethod<String>('label');
}
