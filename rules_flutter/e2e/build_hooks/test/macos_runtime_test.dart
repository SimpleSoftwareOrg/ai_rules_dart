// Launches the macOS app's binary and reads what the packages' libraries
// returned (`lib/main.dart` writes it to
// `$TMPDIR/build_hooks_result.txt`): the hook libraries and sqlite3's load
// from Contents/Frameworks by the names the manifest gives them.
//
// The engine needs a GUI session (an Aqua login session, as on the CI Mac,
// which logs in by itself): without one the test says so and passes as a
// skip. The target is `manual`. The binary is started directly, not through
// `open`, with a TMPDIR of the test's own.

// This check's diagnostics are its product.
// ignore_for_file: avoid_print

import 'dart:io';

final _expected = RegExp(
  r'^build_hooks: sqlite=3\.\d+\.\d+ add=5 times=42 .* '
  r'cupertino=60s,cert-refused$',
);
const _timeout = Duration(seconds: 60);

Future<void> main() async {
  final String? session = _launchdSession();
  if (session != 'Aqua') {
    print(
      'SKIPPED: no GUI session (launchctl managername: '
      '${session ?? 'unknown'}, not Aqua), so the app cannot start. Run it '
      'from a logged-in desktop session to check the launch.',
    );
    return;
  }
  final String root =
      '${Platform.environment['TEST_SRCDIR']}/'
      '${Platform.environment['TEST_WORKSPACE']}';
  final tmp = Directory.systemTemp.createTempSync('build_hooks_macos_run');
  Process? app;
  String? failure;
  try {
    final ProcessResult unzip = Process.runSync('unzip', [
      '-q',
      '$root/app_macos.zip',
      '-d',
      tmp.path,
    ]);
    if (unzip.exitCode != 0) {
      throw StateError('unzip failed: ${unzip.stderr}');
    }
    final markerDir = Directory('${tmp.path}/tmp')..createSync();
    final marker = File('${markerDir.path}/build_hooks_result.txt');
    final binary = '${tmp.path}/app_macos.app/Contents/MacOS/app_macos';
    print('Launching $binary ...');
    app = await Process.start(
      binary,
      const [],
      environment: {...Platform.environment, 'TMPDIR': markerDir.path},
    );
    final output = StringBuffer();
    app.stdout.transform(systemEncoding.decoder).listen(output.write);
    app.stderr.transform(systemEncoding.decoder).listen(output.write);
    var exited = false;
    app.exitCode.then((_) => exited = true).ignore();

    final DateTime deadline = DateTime.now().add(_timeout);
    while (!marker.existsSync() &&
        !exited &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!marker.existsSync()) {
      failure =
          'the app wrote no ${marker.path} '
          '(${exited ? 'it exited' : 'timed out'}). Its output:\n$output';
    } else {
      final String line = marker.readAsStringSync().trim();
      if (_expected.hasMatch(line)) {
        print('OK: $line');
      } else {
        failure = 'the app wrote "$line". Its output:\n$output';
      }
    }
  } finally {
    app?.kill();
    await app?.exitCode;
    tmp.deleteSync(recursive: true);
  }
  if (failure != null) {
    stderr.writeln('FAIL: $failure');
    exit(1);
  }
}

/// The launchd session this process runs in (`Aqua` in a logged-in desktop
/// session; `Background` or `System` over SSH or from a daemon), or null.
String? _launchdSession() {
  try {
    final ProcessResult result = Process.runSync('launchctl', ['managername']);
    if (result.exitCode != 0) return null;
    return (result.stdout as String).trim();
  } on ProcessException {
    return null;
  }
}
