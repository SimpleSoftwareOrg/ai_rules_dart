import 'package:flutter/services.dart';

/// Client of a native plugin whose `register(with:)` is `@MainActor`.
class MainActorPlugin {
  /// Creates a [MainActorPlugin].
  const MainActorPlugin();

  static const MethodChannel _channel = MethodChannel(
    'rules_flutter/main_actor',
  );

  /// The plugin's answer; without a registered plugin the call throws.
  Future<String?> answer() => _channel.invokeMethod<String>('answer');
}
