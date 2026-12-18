import 'package:flutter/services.dart';

/// Dart registration entry point for [GitBeta].
class GitBetaDart {
  /// Registers the Android Dart implementation.
  static void registerWith() {}
}

/// Beta plugin loaded from a git repository subdirectory.
class GitBeta {
  static const MethodChannel _channel = MethodChannel('dev.rdf.git_beta');

  /// Returns a label from the Android platform side.
  static Future<String?> label() => _channel.invokeMethod<String>('label');
}
