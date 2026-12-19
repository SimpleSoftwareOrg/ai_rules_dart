/// Starts the Linux desktop bundle through `FlutterBundleInfo.bundle` and
/// `FlutterBundleInfo.executable_path`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  late Map<String, dynamic> probe;
  late Directory bundleDir;
  late File executable;

  setUpAll(() {
    final probeRlocation = Platform.environment['LINUX_BUNDLE_PROBE'];
    if (probeRlocation == null || probeRlocation.isEmpty) {
      throw StateError('LINUX_BUNDLE_PROBE env var is required');
    }
    final runfiles = Runfiles.create();
    final probePath = runfiles.rlocation(probeRlocation);
    probe =
        jsonDecode(File(probePath).readAsStringSync()) as Map<String, dynamic>;
    bundleDir = Directory(
      runfiles.rlocation(probe['bundle_rlocation'] as String),
    );
    executable = File('${bundleDir.path}/${probe['executable_path']}');
  });

  test('FlutterBundleInfo describes the Linux desktop bundle', () {
    expect(probe['platform'], equals('linux'));
    expect(probe['app_name'], equals('hello_world_linux'));
    expect(probe['application_id'], equals('com.example.helloworld'));
    expect(bundleDir.existsSync(), isTrue);
    expect(executable.existsSync(), isTrue);
    final mode = executable.statSync().mode;
    expect(mode & 0x49, isNonZero, reason: 'executable bit must be set');
  });

  test('executable_path launches without loader errors', () async {
    final process = await Process.start(executable.path, const []);
    final stdoutBuffer = StringBuffer();
    final stderrBuffer = StringBuffer();
    final outDone = process.stdout
        .transform(utf8.decoder)
        .listen(stdoutBuffer.write)
        .asFuture<void>();
    final errDone = process.stderr
        .transform(utf8.decoder)
        .listen(stderrBuffer.write)
        .asFuture<void>();

    int? exitCode;
    try {
      exitCode = await process.exitCode.timeout(
        const Duration(milliseconds: 500),
      );
    } on TimeoutException {
      // With a display server active, the GTK app stays alive; kill cleanly.
      process.kill();
      exitCode = await process.exitCode.timeout(const Duration(seconds: 5));
    }

    await Future.wait([outDone, errDone]);
    final stderrText = stderrBuffer.toString();
    expect(
      stderrText,
      isNot(contains('error while loading shared libraries')),
      reason: 'stderr was:\n$stderrText',
    );
    expect(
      stderrText,
      isNot(contains('Exec format error')),
      reason: 'stderr was:\n$stderrText',
    );
    // Process either stayed alive until SIGTERM or exited from GTK/Flutter.
    expect(exitCode, isNotNull);
  });
}
