import 'package:flutter/services.dart';

class LabSwift {
  static const MethodChannel _channel = MethodChannel('lab_swift');
  static Future<String?> platformVersion() => _channel.invokeMethod<String>('getPlatformVersion');
}
