import 'package:flutter/services.dart';

class LabObjc {
  static const MethodChannel _channel = MethodChannel('lab_objc');
  static Future<String?> platformVersion() => _channel.invokeMethod<String>('getPlatformVersion');
}
