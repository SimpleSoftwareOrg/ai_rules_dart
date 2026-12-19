/// Starts the Linux desktop bundle through `FlutterBundleInfo.bundle` and
/// `FlutterBundleInfo.executable_path`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  final probePath = Platform.environment['LINUX_BUNDLE_PROBE'];
  if (testSrcDir == null || testWorkspace == null || probePath == null) {
    throw StateError(
      'Missing TEST_SRCDIR, TEST_WORKSPACE, or LINUX_BUNDLE_PROBE',
    );
  }

  final probeFile = File('$testSrcDir/$testWorkspace/$probePath');
  final probe =
      jsonDecode(probeFile.readAsStringSync()) as Map<String, dynamic>;
  if (probe['platform'] != 'linux' ||
      probe['app_name'] != 'app' ||
      probe['application_id'] != 'com.example.linuxexample') {
    throw StateError('Unexpected FlutterBundleInfo probe: $probe');
  }

  final bundleDir = Directory(
    '$testSrcDir/$testWorkspace/${probe['bundle_short_path']}',
  );
  if (!bundleDir.existsSync()) {
    throw StateError('Bundle directory missing: ${bundleDir.path}');
  }

  final executable = File('${bundleDir.path}/${probe['executable_path']}');
  if (!executable.existsSync()) {
    throw StateError('Executable missing: ${executable.path}');
  }
  final mode = executable.statSync().mode;
  if (mode & 0x49 == 0) {
    throw StateError('Executable bit unset on ${executable.path} ($mode)');
  }

  final process = await Process.start(executable.path, const []);
  final stderrBuffer = StringBuffer();
  final stdoutDone = process.stdout.drain<void>();
  final stderrDone = process.stderr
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

  await Future.wait([stdoutDone, stderrDone]);
  final stderrText = stderrBuffer.toString();
  if (stderrText.contains('error while loading shared libraries') ||
      stderrText.contains('Exec format error')) {
    throw StateError(
      'Dynamic loader failed for ${executable.path} (exit $exitCode):\n'
      '$stderrText',
    );
  }
}
