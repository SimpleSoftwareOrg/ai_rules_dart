import 'dart:io';

void main() {
  final path = Platform.environment['R8_MAPPING'];
  final runfiles = Platform.environment['TEST_SRCDIR'];
  if (path == null || path.isEmpty || runfiles == null) {
    throw StateError('R8_MAPPING or TEST_SRCDIR is unset');
  }
  final mapping = File('$runfiles/$path').readAsStringSync();
  for (final expected in const [
    'dev.rdf.android_kotlin_plugins.MainActivity -> dev.rdf.android_kotlin_plugins.MainActivity:',
    'dev.rdf.android_kotlin_plugins.AppPayload ->',
    r'dev.rdf.android_kotlin_plugins.AppPayload$$serializer ->',
    r'dev.rdf.android_kotlin_plugins.AppPayload$Companion ->',
    'dev.rdf.android_kotlin_plugins.AppParcel ->',
    r'dev.rdf.android_kotlin_plugins.AppParcel$Creator ->',
    'com.bbflight.background_downloader.RetryConfig ->',
    r'com.bbflight.background_downloader.RetryConfig$$serializer ->',
    r'com.bbflight.background_downloader.RetryConfig$Companion ->',
  ]) {
    if (!mapping.contains(expected)) {
      throw StateError('Expected R8 mapping to preserve `$expected`');
    }
  }
}
