import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'lab_plugin_platform_interface.dart';

/// An implementation of [LabPluginPlatform] that uses method channels.
class MethodChannelLabPlugin extends LabPluginPlatform {
  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final methodChannel = const MethodChannel('lab_plugin');

  @override
  Future<String?> getPlatformVersion() async {
    final version = await methodChannel.invokeMethod<String>(
      'getPlatformVersion',
    );
    return version;
  }
}
