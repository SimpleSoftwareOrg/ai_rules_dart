/// Shared helpers for verifying resolved app versions across bundle outputs.
library;

// Diagnostics are printed directly to the Bazel test log.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// Expected (version, buildNumber) pairs for the pubspec target and the
/// attribute-override target. When `EXPECTED_VERSION` / `EXPECTED_BUILD_NUMBER`
/// are passed (the flag-override run in `e2e.yaml`), flags take precedence over
/// both `pubspec.yaml` and rule attributes.
typedef ExpectedVersions = ({
  String pubspecVersion,
  String pubspecNumber,
  String attrVersion,
  String attrNumber,
});

/// Returns the expected version strings for default and attribute-override
/// targets based on `EXPECTED_VERSION`, `EXPECTED_BUILD_NUMBER`, and the
/// workspace `pubspec.yaml` runfile.
ExpectedVersions expectedVersions() {
  final flagVersion = Platform.environment['EXPECTED_VERSION'];
  final flagNumber = Platform.environment['EXPECTED_BUILD_NUMBER'];
  final (:version, :buildNumber) = flagVersion != null && flagNumber != null
      ? (version: flagVersion, buildNumber: flagNumber)
      : _readPubspecVersion();
  return (
    pubspecVersion: flagVersion ?? version,
    pubspecNumber: flagNumber ?? buildNumber,
    attrVersion: flagVersion ?? '3.0.0',
    attrNumber: flagNumber ?? '99',
  );
}

/// Reads the `version: <name>+<number>` line from the workspace `pubspec.yaml`
/// runfile.
({String version, String buildNumber}) _readPubspecVersion() {
  final path = resolveRunfile('_main/pubspec.yaml');
  final file = File(path);
  if (!file.existsSync()) {
    stderr.writeln('FAIL: missing pubspec.yaml runfile: $path');
    exit(1);
  }
  final match = RegExp(
    r'^version:[ \t]*(\S+)',
    multiLine: true,
  ).firstMatch(file.readAsStringSync());
  if (match == null) {
    stderr.writeln('FAIL: missing `version:` line in $path');
    exit(1);
  }
  final raw = match.group(1)!;
  final plus = raw.indexOf('+');
  if (plus <= 0 || plus == raw.length - 1) {
    stderr.writeln(
      'FAIL: `version: $raw` in $path must have the form '
      '`<version>+<number>`',
    );
    exit(1);
  }
  return (
    version: raw.substring(0, plus),
    buildNumber: raw.substring(plus + 1),
  );
}

/// Resolves [rlocation] (`_main/...`) through Bazel runfiles on Linux, macOS,
/// and Windows.
String resolveRunfile(String rlocation) =>
    Runfiles.create().rlocation(rlocation);

/// Verifies that the JSON file at [path] contains [expectedVersion] under
/// [versionKey] and [expectedNumber] under [numberKey].
bool checkJsonVersion({
  required String label,
  required String path,
  required String expectedVersion,
  required String expectedNumber,
  String versionKey = 'version',
  String numberKey = 'build_number',
}) {
  final file = File(path);
  if (!file.existsSync()) {
    stderr.writeln('FAIL: $label — missing version file: $path');
    return false;
  }
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    stderr.writeln(
      'FAIL: $label — expected JSON object in $path, got $decoded',
    );
    return false;
  }
  final actualVersion = decoded[versionKey];
  final actualNumber = decoded[numberKey];
  if (actualVersion != expectedVersion || actualNumber != expectedNumber) {
    stderr.writeln(
      'FAIL: $label — got ($versionKey=$actualVersion, '
      '$numberKey=$actualNumber), expected '
      '($expectedVersion, $expectedNumber) in $path',
    );
    return false;
  }
  print('OK: $label -> $expectedVersion+$expectedNumber');
  return true;
}

/// Extracts [archivePath] and verifies `CFBundleShortVersionString` and
/// `CFBundleVersion` inside [plistRelativePath] using `plutil`.
bool checkAppleArchiveVersion({
  required String label,
  required String archivePath,
  required String plistRelativePath,
  required String expectedVersion,
  required String expectedNumber,
  bool useDitto = false,
}) {
  if (!File(archivePath).existsSync()) {
    stderr.writeln('FAIL: $label — missing archive: $archivePath');
    return false;
  }
  final tmpDir = Directory.systemTemp.createTempSync('version_all_apple_');
  try {
    final extract = useDitto
        ? Process.runSync('ditto', ['-x', '-k', archivePath, tmpDir.path])
        : Process.runSync('unzip', ['-q', archivePath, '-d', tmpDir.path]);
    if (extract.exitCode != 0) {
      stderr.writeln(
        'FAIL: $label — failed to extract $archivePath: ${extract.stderr}',
      );
      return false;
    }
    final plistPath = '${tmpDir.path}/$plistRelativePath';
    if (!File(plistPath).existsSync()) {
      stderr.writeln('FAIL: $label — missing Info.plist at $plistPath');
      return false;
    }
    final jsonPath = '${tmpDir.path}/info.json';
    final convert = Process.runSync('plutil', [
      '-convert',
      'json',
      '-o',
      jsonPath,
      plistPath,
    ]);
    if (convert.exitCode != 0) {
      stderr.writeln(
        'FAIL: $label — plutil failed on $plistPath: ${convert.stderr}',
      );
      return false;
    }
    return checkJsonVersion(
      label: label,
      path: jsonPath,
      expectedVersion: expectedVersion,
      expectedNumber: expectedNumber,
      versionKey: 'CFBundleShortVersionString',
      numberKey: 'CFBundleVersion',
    );
  } finally {
    tmpDir.deleteSync(recursive: true);
  }
}
