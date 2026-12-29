/// The iOS app as `flutter_dev` hands it to the stock tool: a copy whose file dates follow the content.
///
/// The stock tool installs an iOS app with `simctl install` (a simulator) or with
/// `devicectl`/`ios-deploy` (a device). Over an app that is installed, `simctl install` keeps
/// every file whose size and date did not change, the executable too, and says nothing. Bazel's
/// `.ipa` gives every file the date 1980-01-01, and the stock tool unpacks an `.ipa` with
/// `unzip`, which keeps it: after an edit that keeps a file's size (one letter of a string), the
/// app on the simulator is still the old one. So `flutter_dev` unpacks the app itself and dates
/// each file by its content: a changed file gets another date and is installed; one that did not
/// change keeps its date and is not copied again; the build output stays as Bazel wrote it, and
/// the app's data on the device stays.
///
/// The copy's folder has the name of the app's program. The stock tool looks for the address of the
/// VM service in the lines that a program with the folder's name wrote to the log, and waits forever
/// when the two names differ.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Where under the project `flutter_dev` keeps the app it hands over: one directory per session,
/// named by its process id, so that two sessions of one project do not delete each other's app.
const String iosAppDir = '.dart_tool/flutter_dev/ios_app';

/// How the file of a `flutter_ios_device_debug_app` ends: an `.ipa` under a name that no upload tool takes.
const String debugIosAppSuffix = '.debug_ios_app.zip';

/// Whether [path] is an iOS app bundle: an `.app` directory with its `Info.plist` at the top (a macOS
/// app has it under `Contents/`).
bool isIosAppBundle(String path) =>
    path.endsWith('.app') &&
    File('$path/Info.plist').existsSync() &&
    !Directory('$path/Contents').existsSync();

/// The app to hand to the stock tool for [binary], the build's application binary: for an `.ipa`
/// or an iOS `.app`, a copy in [projectDir]'s [iosAppDir]`/<session>` with the dates of
/// [contentDate]; otherwise null (the stock tool takes [binary] as it is). [session] is this
/// process's id unless a test gives another. The stages of sessions whose process has ended are
/// removed; those of running ones are left alone. [programName] reads the program's name from an
/// `Info.plist`; without one the folder keeps the app's name.
String? stageIosApp(
  String binary,
  String projectDir, {
  int? session,
  String? Function(String plist) programName = _programName,
}) {
  final bool ipa =
      (binary.endsWith('.ipa') || binary.endsWith(debugIosAppSuffix)) &&
      File(binary).existsSync();
  if (!ipa && !isIosAppBundle(binary)) return null;
  final int own = session ?? pid;
  _removeEndedStages(Directory('$projectDir/$iosAppDir'), own);
  final stage = Directory('$projectDir/$iosAppDir/$own');
  if (stage.existsSync()) _removeStage(stage);
  stage.createSync(recursive: true);
  String app;
  if (ipa) {
    final ProcessResult r = Process.runSync(
      'unzip',
      <String>['-q', binary, '-d', stage.path],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
    if (r.exitCode != 0) {
      throw FileSystemException(
        'unzip of the .ipa failed: ${r.stderr}',
        binary,
      );
    }
    final List<FileSystemEntity> apps =
        Directory('${stage.path}/Payload').existsSync()
        ? Directory('${stage.path}/Payload')
              .listSync()
              .where((e) => e is Directory && e.path.endsWith('.app'))
              .toList()
        : const <FileSystemEntity>[];
    if (apps.length != 1) {
      throw FileSystemException(
        'the .ipa holds no single Payload/<name>.app',
        binary,
      );
    }
    app = apps.single.path;
  } else {
    // A tree output of Bazel is read-only; the installer needs to read and copy it, and the dates
    // are set below.
    app = '${stage.path}/${binary.substring(binary.lastIndexOf('/') + 1)}';
    final ProcessResult r = Process.runSync(
      'cp',
      <String>['-R', binary, app],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
    if (r.exitCode != 0) {
      throw FileSystemException('copy of the app failed: ${r.stderr}', binary);
    }
  }
  _makeWritable(app);
  for (final FileSystemEntity e in Directory(
    app,
  ).listSync(recursive: true, followLinks: false)) {
    if (e is File) e.setLastModifiedSync(contentDate(e));
  }
  final String? program = programName('$app/Info.plist');
  if (program == null) return app;
  final named = '${File(app).parent.path}/$program.app';
  return app == named ? app : Directory(app).renameSync(named).path;
}

/// The ids of real iPhones and iPads: 8 and 16 hexadecimal digits, or 40 up to the iPhone X. A
/// simulator's id is a UUID.
final RegExp _phoneId = RegExp(
  r'^([0-9A-F]{8}-[0-9A-F]{16}|[0-9A-F]{40})$',
  caseSensitive: false,
);

/// Why [app], an iOS app of [target], cannot run on [deviceId], or null when it can or nobody knows:
/// a device given by its name or by a part of its id may be of either kind.
String? simulatorAppForPhone(
  String app,
  String target,
  String? deviceId, {
  String? Function(String plist) platformName = _platformName,
}) {
  if (deviceId == null ||
      !_phoneId.hasMatch(deviceId) ||
      platformName('$app/Info.plist') != 'iphonesimulator') {
    return null;
  }
  return '$target was built for the simulator, and $deviceId is an iPhone or iPad. '
      'Name a flutter_ios_device_debug_app of it. Or build it with --bazel-arg=--ios_multi_cpus=arm64, and take out '
      'any other --ios_multi_cpus (.bazelrc, --bazel-arg): Bazel adds them up and the first one counts.';
}

String? _programName(String plist) => _plistValue(plist, 'CFBundleExecutable');

String? _platformName(String plist) => _plistValue(plist, 'DTPlatformName');

/// The text at [key] of [plist], or null when there is none or no `plutil` (not a Mac).
String? _plistValue(String plist, String key) {
  try {
    final ProcessResult r = Process.runSync(
      '/usr/bin/plutil',
      <String>['-extract', key, 'raw', '-o', '-', plist],
      environment: Platform.environment,
      includeParentEnvironment: false,
      stdoutEncoding: utf8,
    );
    final String value = (r.stdout as String).trim();
    return r.exitCode != 0 || value.isEmpty ? null : value;
  } on ProcessException {
    return null;
  }
}

/// Deletes [stage], made writable first: a run that ended between the copy of a read-only build
/// and its `chmod` leaves a stage that `deleteSync` alone cannot remove.
void _removeStage(Directory stage) {
  _makeWritable(stage.path);
  stage.deleteSync(recursive: true);
}

void _makeWritable(String path) {
  final ProcessResult r = Process.runSync(
    'chmod',
    <String>['-R', 'u+w', path],
    environment: Platform.environment,
    includeParentEnvironment: false,
  );
  if (r.exitCode != 0) {
    throw FileSystemException('chmod -R u+w failed: ${r.stderr}', path);
  }
}

/// Removes the stages in [root] of sessions other than [own] whose process has ended. Another
/// session may remove the same stage at the same time, so a failure here is not an error: the
/// stage is left for a later run.
void _removeEndedStages(Directory root, int own) {
  if (!root.existsSync()) return;
  for (final FileSystemEntity e in root.listSync(followLinks: false)) {
    final int? session = int.tryParse(
      e.path.substring(e.path.lastIndexOf('/') + 1),
    );
    if (e is! Directory || session == null || session == own) continue;
    if (_isRunning(session)) continue;
    try {
      _removeStage(e);
    } on FileSystemException {
      // Removed by another session meanwhile, or not removable now: a later run tries again.
    }
  }
}

/// Whether a process with id [session] runs: `kill -0` sends no signal, it only checks.
bool _isRunning(int session) {
  try {
    return Process.runSync(
          'kill',
          <String>['-0', '$session'],
          environment: Platform.environment,
          includeParentEnvironment: false,
        ).exitCode ==
        0;
  } on ProcessException {
    return true; // No way to tell: keep the stage.
  }
}

/// A date that follows [file]'s content: 2001-01-01 plus up to 2^30 seconds (34 years), by a 32-bit
/// FNV-1a hash of its bytes. Two files of other content get the same date about once in 10^9.
DateTime contentDate(File file) {
  var hash = 0x811c9dc5;
  final RandomAccessFile raf = file.openSync();
  try {
    final buffer = Uint8List(1 << 20);
    for (;;) {
      final int n = raf.readIntoSync(buffer);
      if (n == 0) break;
      for (var i = 0; i < n; i++) {
        hash = ((hash ^ buffer[i]) * 0x01000193) & 0xffffffff;
      }
    }
  } finally {
    raf.closeSync();
  }
  return DateTime.utc(2001).add(Duration(seconds: hash & 0x3fffffff));
}
