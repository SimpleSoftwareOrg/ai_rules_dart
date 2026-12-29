/// Verifies that `flutter_ios_device_debug_app` builds a debug app for an
/// iPhone in a test build that names neither a mode nor a CPU: the file is no
/// `.ipa`, the app inside names the device's platform, and it carries the
/// Dart kernel that hot reload needs.
library;

import 'dart:io';

void main() {
  final zip =
      '${Platform.environment['TEST_SRCDIR']}/${Platform.environment['TEST_WORKSPACE']}'
      '/app_iphone_unsigned.debug_ios_app.zip';
  final tmpDir = Directory.systemTemp.createTempSync('ios_device_debug_test');
  try {
    _run('unzip', ['-q', zip, '-d', tmpDir.path]);
    final app = Directory('${tmpDir.path}/Payload').listSync().single.path;
    final platform = _run('plutil', [
      '-extract',
      'DTPlatformName',
      'raw',
      '$app/Info.plist',
    ]).trim();
    if (platform != 'iphoneos') {
      _fail('the app is for $platform, not for iphoneos');
    }
    final kernel = Directory(app)
        .listSync(recursive: true)
        .where((f) => f.path.endsWith('/flutter_assets/kernel_blob.bin'));
    if (kernel.length != 1) {
      _fail('expected one kernel_blob.bin of a debug app, found $kernel');
    }
  } finally {
    tmpDir.deleteSync(recursive: true);
  }
}

String _run(String command, List<String> args) {
  final result = Process.runSync(command, args);
  if (result.exitCode != 0) _fail('$command $args: ${result.stderr}');
  return result.stdout as String;
}

Never _fail(String message) {
  stderr.writeln('FAIL: $message');
  exit(1);
}
