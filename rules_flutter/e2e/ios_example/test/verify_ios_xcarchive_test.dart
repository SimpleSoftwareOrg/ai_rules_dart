/// Verifies the `.xcarchive` structure produced by `xcarchive`
/// (`@rules_apple//apple:xcarchive.bzl`) for a release `flutter_ios_app` built
/// with `-c opt`, `--ios_multi_cpus=arm64`, `--apple_generate_dsym`, and
/// ad-hoc signing (`-`):
///
/// * `Products/Applications/*.app` exists and carries the arm64 AOT `App.framework`.
/// * `dSYMs/` contains `.dSYM` bundles for the runner `.app`, `App.framework`,
///   `Flutter.framework`, and `DsymProbePlugin.framework`.
/// * Both the archive `Info.plist` (`ApplicationProperties`) and the embedded
///   `.app/Info.plist` record the app's `CFBundleIdentifier`,
///   `CFBundleShortVersionString`, and `CFBundleVersion`.
library;

// This script's diagnostics are its product: it reports what it found in the
// built artifact to the bazel test log, so `print` is its output channel
// rather than a stray debugging statement.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'ios_bundle_reader.dart';

const _expectedBundleId = 'com.rulesflutter.ios.example.archive';
const _expectedShortVersion = '3.4.5';
const _expectedBuildVersion = '678';

void main() {
  final srcDir = Platform.environment['TEST_SRCDIR'];
  final workspace = Platform.environment['TEST_WORKSPACE'];
  if (srcDir == null || workspace == null) {
    abort('FAIL: missing TEST_SRCDIR or TEST_WORKSPACE env vars');
  }

  final files = allFiles(Directory('$srcDir/$workspace'));
  final archiveInfoPlist = takeSingle(
    files,
    (f) =>
        f.parent.path.endsWith('.xcarchive') &&
        f.uri.pathSegments.last == 'Info.plist',
    'one .xcarchive/Info.plist in runfiles',
  );
  final archiveDir = archiveInfoPlist.parent;

  final report = BundleReport();
  final archivePlist = _readPlist(archiveInfoPlist);
  final appProps = archivePlist['ApplicationProperties'];
  if (appProps is! Map<String, Object?>) {
    abort('FAIL: ApplicationProperties missing in ${archiveInfoPlist.path}');
  }

  final appRelativePath = appProps['ApplicationPath'] as String?;
  report
    ..check(
      'ApplicationPath points under Applications/*.app',
      ok:
          appRelativePath != null &&
          appRelativePath.startsWith('Applications/') &&
          appRelativePath.endsWith('.app'),
      found: '$appRelativePath',
    )
    ..check(
      'archive ApplicationProperties CFBundleIdentifier matches',
      ok: appProps['CFBundleIdentifier'] == _expectedBundleId,
      found: '${appProps['CFBundleIdentifier']}',
    )
    ..check(
      'archive ApplicationProperties CFBundleShortVersionString matches',
      ok: appProps['CFBundleShortVersionString'] == _expectedShortVersion,
      found: '${appProps['CFBundleShortVersionString']}',
    )
    ..check(
      'archive ApplicationProperties CFBundleVersion matches',
      ok: appProps['CFBundleVersion'] == _expectedBuildVersion,
      found: '${appProps['CFBundleVersion']}',
    );

  final appsDir = Directory('${archiveDir.path}/Products/Applications');
  final appBundles = appsDir.existsSync()
      ? appsDir
            .listSync()
            .whereType<Directory>()
            .where((d) => d.path.endsWith('.app'))
            .toList()
      : <Directory>[];
  report.check(
    'Products/Applications contains exactly one .app bundle',
    ok: appBundles.length == 1,
    found: appsDir.existsSync() ? childNames(appsDir) : 'missing directory',
  );
  if (appBundles.length != 1) exit(1);

  final appBundle = appBundles.single;
  final appBasename = appBundle.uri.pathSegments
      .where((s) => s.isNotEmpty)
      .last;
  if (appRelativePath != null) {
    report.check(
      'ApplicationPath matches Products/Applications/$appBasename',
      ok: appRelativePath == 'Applications/$appBasename',
      found: appRelativePath,
    );
  }

  final appPlistFile = File('${appBundle.path}/Info.plist');
  report.check(
    'Products/Applications/$appBasename/Info.plist exists',
    ok: appPlistFile.existsSync(),
    found: appPlistFile.path,
  );
  String? appExecutableName;
  if (appPlistFile.existsSync()) {
    final appPlist = _readPlist(appPlistFile);
    final executable = appPlist['CFBundleExecutable'];
    report
      ..check(
        '.app Info.plist CFBundleExecutable is a non-empty string',
        ok: executable is String && executable.isNotEmpty,
        found: '$executable',
      )
      ..check(
        '.app Info.plist CFBundleIdentifier matches',
        ok: appPlist['CFBundleIdentifier'] == _expectedBundleId,
        found: '${appPlist['CFBundleIdentifier']}',
      )
      ..check(
        '.app Info.plist CFBundleShortVersionString matches',
        ok: appPlist['CFBundleShortVersionString'] == _expectedShortVersion,
        found: '${appPlist['CFBundleShortVersionString']}',
      )
      ..check(
        '.app Info.plist CFBundleVersion matches',
        ok: appPlist['CFBundleVersion'] == _expectedBuildVersion,
        found: '${appPlist['CFBundleVersion']}',
      );
    if (executable is String && executable.isNotEmpty) {
      appExecutableName = executable;
    }
  }

  final appFrameworkBin = File(
    '${appBundle.path}/Frameworks/App.framework/App',
  );
  report.check(
    'App.framework/App exists inside archived .app',
    ok: appFrameworkBin.existsSync(),
    found: appFrameworkBin.path,
  );
  if (appFrameworkBin.existsSync()) {
    final macho = parseMachO(readOrAbort(appFrameworkBin));
    report.check(
      'App.framework/App is an arm64 iOS device Mach-O',
      ok:
          macho.cpuType == machOArm64CpuType &&
          macho.platform == machOPlatformIos,
      found:
          'cpuType=0x${macho.cpuType.toRadixString(16)} '
          'platform=${macho.platform}',
    );
  }

  final dsymsDir = Directory('${archiveDir.path}/dSYMs');
  report.check(
    'dSYMs/ directory exists in .xcarchive',
    ok: dsymsDir.existsSync(),
    found: dsymsDir.path,
  );
  if (dsymsDir.existsSync()) {
    // rules_apple names the runner dSYM and its DWARF binary from the
    // linked bundle/executable (CFBundleExecutable), not from the archived
    // .app directory that xcarchive names from Info.plist's CFBundleName.
    final runnerName =
        appExecutableName ??
        appBasename.substring(0, appBasename.length - '.app'.length);
    for (final entry in <String>[
      '$runnerName.app.dSYM/Contents/Resources/DWARF/$runnerName',
      'App.framework.dSYM/Contents/Resources/DWARF/App',
      'Flutter.framework.dSYM/Contents/Resources/DWARF/Flutter',
      'DsymProbePlugin.framework.dSYM/Contents/Resources/DWARF/DsymProbePlugin',
    ]) {
      final dsymBinary = File('${dsymsDir.path}/$entry');
      report.check(
        'dSYMs/$entry exists',
        ok: dsymBinary.existsSync(),
        found: childNames(dsymsDir),
      );
    }
  }

  if (!report.passed) exit(1);
  print(
    'PASS: .xcarchive contains Products/Applications/$appBasename, '
    'dSYMs/, and version $_expectedShortVersion ($_expectedBuildVersion)',
  );
}

Map<String, Object?> _readPlist(File plistFile) {
  final result = Process.runSync('/usr/bin/plutil', [
    '-convert',
    'json',
    '-o',
    '-',
    plistFile.path,
  ], stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    abort('FAIL: plutil failed on ${plistFile.path}: ${result.stderr}');
  }
  final decoded = jsonDecode(result.stdout as String);
  if (decoded is! Map<String, Object?>) {
    abort('FAIL: expected dictionary plist in ${plistFile.path}');
  }
  return decoded;
}
