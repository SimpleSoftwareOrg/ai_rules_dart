/// Build hooks in a macOS app: checks the bundle of :app_hooks and launches
/// it.
///
/// The bundle: `objective_c.dylib` (built by objective_c's own build hook on
/// the Mac) and `libsqlite3.dylib` (rules_dart's replacement of sqlite3's
/// hook) are in Contents/Frameworks, objective_c's with the install name
/// `@rpath/objective_c.dylib`, and `codesign --verify --deep --strict`
/// accepts the app, though its name has an accent (#1817).
///
/// The run: the app's binary is launched directly and must print
/// `macos_example_hooks sqlite=HELLO objc=hello`: both libraries loaded and
/// answered. It is read off stdout, not a file: the app is sandboxed
/// (the macro's Release.entitlements), so its temporary directory is its
/// container's, whatever TMPDIR says. It needs a GUI session, so it is
/// `manual` and `exclusive`; the macOS CI leg runs it by name. Run:
///   bazel test -c opt :verify_macos_hooks_app_test --test_tag_filters= \
///     --strategy=TestRunner=standalone
library;

// This script's diagnostics are its product: it reports what it found in
// the built artifact to the bazel test log, so `print` is its output
// channel rather than a stray debugging statement.
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _bundleName = 'Café Hooks';
const _expected = 'macos_example_hooks sqlite=HELLO objc=hello';
const _timeout = Duration(seconds: 30);

Future<void> main() async {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  if (testSrcDir == null || testWorkspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }
  final zipPath = '$testSrcDir/$testWorkspace/app_hooks.zip';
  if (!File(zipPath).existsSync()) {
    stderr.writeln('Bundle zip not found at $zipPath');
    exit(1);
  }

  final tmpDir = Directory.systemTemp.createTempSync('macos_hooks_app');
  Process? app;
  var failed = false;
  void fail(String message) {
    stderr.writeln('FAIL: $message');
    failed = true;
  }

  try {
    final unzip = Process.runSync('unzip', ['-q', zipPath, '-d', tmpDir.path]);
    if (unzip.exitCode != 0) {
      stderr.writeln('Failed to extract zip: ${unzip.stderr}');
      exit(1);
    }
    final appPath = '${tmpDir.path}/$_bundleName.app';
    final frameworks = '$appPath/Contents/Frameworks';

    for (final name in ['objective_c.dylib', 'libsqlite3.dylib']) {
      if (File('$frameworks/$name').existsSync()) {
        print('OK: Contents/Frameworks/$name');
      } else {
        fail('Contents/Frameworks/$name is missing');
      }
    }
    final otool = Process.runSync('otool', [
      '-D',
      '$frameworks/objective_c.dylib',
    ]);
    final installName = '${otool.stdout}'.trim().split('\n').last.trim();
    if (installName == '@rpath/objective_c.dylib') {
      print('OK: objective_c.dylib has the install name $installName');
    } else {
      fail('objective_c.dylib has the install name "$installName"');
    }
    final codesign = Process.runSync('codesign', [
      '--verify',
      '--deep',
      '--strict',
      appPath,
    ]);
    if (codesign.exitCode == 0) {
      print('OK: codesign --verify --deep --strict');
    } else {
      fail('codesign --verify --deep --strict: ${codesign.stderr}');
    }
    // A release step says so: without its `-c opt` it gets a debug one.
    final isDebug = Directory(appPath)
        .listSync(recursive: true, followLinks: false)
        .any((entity) => entity.path.endsWith('/kernel_blob.bin'));
    if (isDebug && Platform.environment['EXPECTED_MODE'] == 'release') {
      fail('this step wants the release, but the app is a debug one');
    }
    if (failed) exit(1);

    final binary = '$appPath/Contents/MacOS/Runner';
    print('Launching $binary ...');
    app = await Process.start(binary, const []);
    final line = Completer<String>();
    final output = <String>[];
    for (final stream in [app.stdout, app.stderr]) {
      stream.transform(utf8.decoder).transform(const LineSplitter()).listen((
        text,
      ) {
        output.add(text);
        final at = text.indexOf('macos_example_hooks');
        if (at >= 0 && !line.isCompleted) line.complete(text.substring(at));
      });
    }
    String? contents;
    try {
      contents = (await line.future.timeout(_timeout)).trim();
    } on TimeoutException {
      stderr
        ..writeln(
          'FAIL: the app printed no macos_example_hooks line in '
          '${_timeout.inSeconds}s (a library failed to load?). Its output:',
        )
        ..writeln(output.join('\n'));
      exit(1);
    }
    print('App recorded: "$contents"');
    if (contents != _expected) {
      stderr.writeln('FAIL: expected "$_expected".');
      exit(1);
    }
    print('OK: macos_example_hooks: sqlite3 and objective_c answered');
  } finally {
    app?.kill();
    tmpDir.deleteSync(recursive: true);
  }
}
