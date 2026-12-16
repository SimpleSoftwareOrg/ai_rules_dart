/// Verifies that the iOS simulator bundle of `:hello_world_ios` and the macOS
/// bundle of `:hello_world_macos` carry the Runner files Xcode copies besides
/// code and the asset catalog (#425).
///
/// Nothing in the BUILD file lists them: both macros glob `<platform>/Runner`
/// for `*.lproj/*.strings`, `*.lproj/*.stringsdict`, `*.xcstrings`,
/// `PrivacyInfo.xcprivacy` and `GoogleService-Info.plist`. The test checks
/// that `de.lproj` and `en.lproj` stay folders, that the string catalog
/// `Localizable.xcstrings` is compiled into `<lang>.lproj/Localizable.strings`,
/// and that the other two files sit at the root of the app (iOS) or in
/// `Contents/Resources` (macOS). The runner's `AppDelegate` logs the German
/// texts when launched with `-AppleLanguages "(de)"`.
library;

// This script's diagnostics are its product: it reports what it found in the
// built artifacts to the bazel test log, so `print` is its output channel.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

var _failed = false;

void _check(bool ok, String what) {
  if (ok) {
    print('OK: $what');
  } else {
    stderr.writeln('FAIL: $what');
    _failed = true;
  }
}

/// The JSON form of the property list or strings file at [path].
Map<String, dynamic> _plist(String path) {
  final result = Process.runSync('plutil', [
    '-convert',
    'json',
    '-o',
    '-',
    path,
  ], stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    stderr.writeln('FAIL: could not read $path: ${result.stderr}');
    _failed = true;
    return const {};
  }
  return json.decode(result.stdout as String) as Map<String, dynamic>;
}

void _checkResources(String label, String resources) {
  const key = 'NSLocationWhenInUseUsageDescription';
  final de = _plist('$resources/de.lproj/InfoPlist.strings');
  _check(
    de[key] == 'Hello World zeigt, wo du bist.',
    '$label: de.lproj/InfoPlist.strings has the German permission text',
  );
  final en = _plist('$resources/en.lproj/InfoPlist.strings');
  _check(
    en[key] == 'Hello World shows where you are.',
    '$label: en.lproj/InfoPlist.strings has the English permission text',
  );
  _check(
    File('$resources/de.lproj/Plurals.stringsdict').existsSync(),
    '$label: de.lproj/Plurals.stringsdict is bundled',
  );
  final greeting = _plist('$resources/de.lproj/Localizable.strings');
  _check(
    greeting['greeting'] == 'Hallo',
    '$label: Localizable.xcstrings is compiled into de.lproj',
  );
  _check(
    File('$resources/PrivacyInfo.xcprivacy').existsSync(),
    '$label: the app privacy manifest PrivacyInfo.xcprivacy is bundled',
  );
  final firebase = _plist('$resources/GoogleService-Info.plist');
  _check(
    firebase['PROJECT_ID'] == 'hello-world-placeholder',
    '$label: GoogleService-Info.plist is bundled',
  );
}

void main() {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  if (testSrcDir == null || testWorkspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }
  final tmp = Directory.systemTemp.createTempSync('hello_world_runner_res_');
  try {
    for (final (label, zip, resources) in [
      (
        'iOS',
        '$testSrcDir/$testWorkspace/hello_world_ios.ipa',
        'Payload/Hello World.app',
      ),
      (
        'macOS',
        '$testSrcDir/$testWorkspace/hello_world_macos.zip',
        'Hello World.app/Contents/Resources',
      ),
    ]) {
      final out = '${tmp.path}/$label';
      final unzip = Process.runSync('unzip', ['-q', zip, '-d', out]);
      if (unzip.exitCode != 0) {
        stderr.writeln('FAIL: unzip $zip: ${unzip.stderr}');
        exit(1);
      }
      _checkResources(label, '$out/$resources');
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
  if (_failed) exit(1);
  print('PASS: both bundles carry the Runner strings and files');
}
