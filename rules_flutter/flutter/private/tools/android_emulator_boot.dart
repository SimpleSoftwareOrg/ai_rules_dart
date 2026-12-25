/// Shared Android emulator AVD preparation, snapshot restore, guest clock
/// sync, and cold-boot fallback helper used by `flutter_integration_test`,
/// `flutter_drive_test`, and the AVD snapshot builder.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'test_support.dart';

/// Snapshot name saved into the reusable AVD directory and restored on boot.
const String androidSnapshotName = 'rdf';

/// Placeholder replacing the build-time AVD directory inside saved `.ini` files.
const String avdDirPlaceholder = '__ANDROID_AVD_DIR__';

/// Placeholder replacing the build-time AVD home inside saved `.ini` files.
const String avdHomePlaceholder = '__ANDROID_AVD_HOME__';

/// Placeholder replacing the build-time SDK root inside saved `.ini` files.
const String sdkRootPlaceholder = '__ANDROID_SDK_ROOT__';

/// Default cap for a snapshot boot attempt before falling back to cold boot.
const Duration defaultSnapshotBootTimeout = Duration(seconds: 60);

/// Callback running `adb` against the booted emulator serial.
typedef AndroidAdbRunner = Future<ProcessResult> Function(
  List<String> args, {
  Duration timeout,
});

/// Adapts cold-boot `config.ini` text (`fastboot.forceColdBoot=yes`) so the
/// AVD permits snapshot save and restore (`fastboot.forceColdBoot=no`).
String buildAndroidSnapshotAvdConfigContent(String coldConfigContent) =>
    coldConfigContent.replaceFirst(
      'fastboot.forceColdBoot=yes',
      'fastboot.forceColdBoot=no',
    );

/// Builds command-line flags for the pinned Android `emulator`.
///
/// When [snapshotName] is provided, restores that snapshot without wiping data
/// or saving on exit (`-snapshot <name> -no-snapshot-save`). When [snapshotName]
/// is null and [coldBoot] is true, performs a clean cold boot with
/// `-no-snapshot -no-snapshot-save -no-snapshot-load -wipe-data`. When
/// [coldBoot] is false (used when booting the seed AVD to save a snapshot),
/// passes `-no-snapshot-load -no-snapshot-save` so the seed boots cleanly
/// without `-wipe-data` disabling snapshots.
List<String> buildAndroidEmulatorBootArguments({
  required String avdName,
  required int consolePort,
  required int adbPort,
  String? snapshotName,
  bool coldBoot = true,
}) => <String>[
  '-avd',
  avdName,
  '-no-window',
  '-no-audio',
  '-no-boot-anim',
  '-cores',
  '2',
  if (snapshotName != null && snapshotName.isNotEmpty) ...<String>[
    '-snapshot',
    snapshotName,
    '-no-snapshot-save',
  ] else if (coldBoot) ...<String>[
    '-no-snapshot',
    '-no-snapshot-save',
    '-no-snapshot-load',
    '-wipe-data',
  ] else ...<String>[
    '-no-snapshot-load',
    '-no-snapshot-save',
  ],
  '-gpu',
  'swiftshader_indirect',
  '-accel',
  'on',
  '-ports',
  '$consolePort,$adbPort',
  '-no-metrics',
];

/// Rewrites absolute build-time AVD and SDK paths in [content] to
/// relocatable placeholders so the saved AVD can be copied into any `tmp` dir.
String rewriteSnapshotIniForSave(
  String content, {
  required List<String> avdDirPrefixes,
  required List<String> avdHomePrefixes,
  required List<String> sdkRootPrefixes,
}) {
  final replacements = <({String prefix, String placeholder})>[
    for (final String p in avdDirPrefixes)
      if (p.isNotEmpty) (prefix: p, placeholder: avdDirPlaceholder),
    for (final String p in avdHomePrefixes)
      if (p.isNotEmpty) (prefix: p, placeholder: avdHomePlaceholder),
    for (final String p in sdkRootPrefixes)
      if (p.isNotEmpty) (prefix: p, placeholder: sdkRootPlaceholder),
  ]..sort((a, b) => b.prefix.length.compareTo(a.prefix.length));

  var updated = content;
  for (final (:prefix, :placeholder) in replacements) {
    updated = updated.replaceAll(prefix, placeholder);
  }
  return updated;
}

/// Expands relocatable AVD and SDK placeholders in [content] to the active
/// run's [avdDir], [avdHomeDir], and [sdkRoot].
///
/// Also updates any legacy absolute `android.avd.home`, `android.sdk.root`, or
/// matching prefixes if an `.ini` file still carries unreplaced host paths.
String rewriteSnapshotIniForRestore(
  String content, {
  required String avdDir,
  required String avdHomeDir,
  required String sdkRoot,
}) {
  String updated = content
      .replaceAll(avdDirPlaceholder, avdDir)
      .replaceAll(avdHomePlaceholder, avdHomeDir)
      .replaceAll(sdkRootPlaceholder, sdkRoot);

  // Fallback for any `.ini` lines that still carry raw `android.avd.home` or
  // `android.sdk.root` host prefixes.
  final String? oldAvdHome = _iniPropertyValue(updated, 'android.avd.home');
  if (oldAvdHome != null && oldAvdHome.isNotEmpty && oldAvdHome != avdHomeDir) {
    updated = updated.replaceAll('$oldAvdHome/../avd/test.avd', avdDir);
    updated = updated.replaceAll('$oldAvdHome/test.avd', avdDir);
    updated = updated.replaceAll(oldAvdHome, avdHomeDir);
  }
  final String? oldSdkRoot = _iniPropertyValue(updated, 'android.sdk.root');
  if (oldSdkRoot != null && oldSdkRoot.isNotEmpty && oldSdkRoot != sdkRoot) {
    updated = updated.replaceAll(oldSdkRoot, sdkRoot);
  }
  return updated;
}

String? _iniPropertyValue(String content, String key) {
  for (final String rawLine in content.split('\n')) {
    final String line = rawLine.trim();
    if (!line.startsWith(key)) continue;
    final int eq = line.indexOf('=');
    if (eq < 0) continue;
    if (line.substring(0, eq).trim() == key) {
      return line.substring(eq + 1).trim();
    }
  }
  return null;
}

/// Removes emulator lock files/directories inside [avdDir] left behind after
/// saving or copying an AVD.
void removeAvdLockFiles(Directory avdDir) {
  if (!avdDir.existsSync()) return;
  for (final FileSystemEntity entity in avdDir.listSync(followLinks: false)) {
    final String name = entity.uri.pathSegments.lastWhere(
      (s) => s.isNotEmpty,
      orElse: () => '',
    );
    if (name == 'multiinstance.lock' || name.endsWith('.lock')) {
      cleanupQuietly(() => entity.deleteSync(recursive: true));
    }
  }
}

/// Rewrites every `*.ini` file recursively under [avdDir] for saving, and
/// removes lock files so the directory is ready to package as a Bazel output.
void sanitizeAndRewriteAvdForSave(
  Directory avdDir, {
  required List<String> avdDirPrefixes,
  required List<String> avdHomePrefixes,
  required List<String> sdkRootPrefixes,
}) {
  removeAvdLockFiles(avdDir);
  for (final FileSystemEntity entity in avdDir.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! File || !entity.path.endsWith('.ini')) continue;
    final String raw = entity.readAsStringSync();
    final String rewritten = rewriteSnapshotIniForSave(
      raw,
      avdDirPrefixes: avdDirPrefixes,
      avdHomePrefixes: avdHomePrefixes,
      sdkRootPrefixes: sdkRootPrefixes,
    );
    if (rewritten != raw) {
      entity.writeAsStringSync(rewritten);
    }
  }
}

/// Rewrites every `*.ini` file recursively under [avdDir] for restoring into a
/// private writable run directory.
void rewriteAvdIniFilesForRestore(
  Directory avdDir, {
  required String avdHomeDir,
  required String sdkRoot,
}) {
  removeAvdLockFiles(avdDir);
  for (final FileSystemEntity entity in avdDir.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! File || !entity.path.endsWith('.ini')) continue;
    final String raw = entity.readAsStringSync();
    final String rewritten = rewriteSnapshotIniForRestore(
      raw,
      avdDir: avdDir.path,
      avdHomeDir: avdHomeDir,
      sdkRoot: sdkRoot,
    );
    if (rewritten != raw) {
      entity.writeAsStringSync(rewritten);
    }
  }
}

/// Returns whether an emulator stdout/stderr line indicates snapshot loading
/// was refused or fell back internally to cold boot.
bool isSnapshotLoadFailureLine(String line) {
  final String lower = line.toLowerCase();
  if (lower.contains('failed to load snapshot') ||
      lower.contains('cannot load snapshot') ||
      lower.contains('unable to load snapshot') ||
      lower.contains('does not have the requested snapshot') ||
      lower.contains('performing a cold boot')) {
    return true;
  }
  if (lower.contains('snapshot') &&
      (lower.contains('incompatible') ||
          lower.contains('not compatible') ||
          lower.contains('corrupt') ||
          lower.contains('mismatch'))) {
    return true;
  }
  return false;
}

/// Formats [utc] in POSIX `MMDDhhmmYYYY.ss` syntax accepted by Android's
/// `toybox date -u`.
String formatAndroidDateUtc(DateTime utc) {
  final DateTime t = utc.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  final String year = t.year.toString().padLeft(4, '0');
  return '${two(t.month)}${two(t.day)}${two(t.hour)}${two(t.minute)}$year.'
      '${two(t.second)}';
}

/// Syncs the restored Android guest's wall clock to the host's UTC clock via
/// `adb shell su 0 date -u` (falling back to `adb shell date -u` if `su 0`
/// is unavailable). Returns `true` when the guest clock command succeeded.
Future<bool> syncAndroidGuestClock({
  required AndroidAdbRunner runAdb,
  DateTime? nowUtc,
  bool Function()? isDisposed,
}) async {
  if (isDisposed?.call() ?? false) return false;
  // ignore: no_wall_clock_in_actions — runtime clock sync for restored VM snapshot
  final DateTime utc = nowUtc ?? DateTime.now().toUtc();
  final String formatted = formatAndroidDateUtc(utc);
  final ProcessResult suResult = await runAdb(<String>[
    'shell',
    'su',
    '0',
    'date',
    '-u',
    formatted,
  ], timeout: const Duration(seconds: 10));
  if (isDisposed?.call() ?? false) return false;
  if (suResult.exitCode == 0) {
    return true;
  }
  final ProcessResult directResult = await runAdb(<String>[
    'shell',
    'date',
    '-u',
    formatted,
  ], timeout: const Duration(seconds: 10));
  if (isDisposed?.call() ?? false) return false;
  if (directResult.exitCode == 0) {
    return true;
  }
  stderr.writeln(
    'android_emulator: warning: failed to sync guest clock after snapshot '
    'restore (su exit ${suResult.exitCode}: ${suResult.stderr}; '
    'direct exit ${directResult.exitCode}: ${directResult.stderr})',
  );
  return false;
}

/// Copies [source] contents into [target] using sparse/reflink copy when
/// available and ensures the copy is user-writable.
Future<void> copyDirectorySparseWritable(
  Directory source,
  Directory target,
) async {
  final String resolvedSrc = source.resolveSymbolicLinksSync();
  target.createSync(recursive: true);

  final String? cpExe = _findSystemBinary('cp');
  final String? chmodExe = _findSystemBinary('chmod');
  var copiedWithCp = false;
  if (cpExe != null) {
    final ProcessResult cpResult = await Process.run(
      cpExe,
      <String>[
        '-RL',
        '--sparse=always',
        '--reflink=auto',
        '$resolvedSrc/.',
        '${target.path}/',
      ],
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
    copiedWithCp = cpResult.exitCode == 0;
  }
  if (!copiedWithCp) {
    if (chmodExe != null && target.existsSync()) {
      await Process.run(
        chmodExe,
        <String>['-R', 'u+w', target.path],
        environment: const <String, String>{},
        includeParentEnvironment: false,
      );
    }
    if (target.existsSync()) {
      for (final FileSystemEntity child in target.listSync(
        followLinks: false,
      )) {
        child.deleteSync(recursive: true);
      }
    }
    _copyDirectoryDartSync(Directory(resolvedSrc), target);
  }

  if (chmodExe != null) {
    await Process.run(
      chmodExe,
      <String>['-R', 'u+w', target.path],
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
  }
}

String? _findSystemBinary(String name) {
  for (final dir in const <String>['/bin', '/usr/bin']) {
    final path = '$dir/$name';
    if (File(path).existsSync()) return path;
  }
  return null;
}

void _copyDirectoryDartSync(Directory source, Directory target) {
  target.createSync(recursive: true);
  for (final FileSystemEntity entity in source.listSync()) {
    final String base = entity.uri.pathSegments.lastWhere(
      (s) => s.isNotEmpty,
      orElse: () => '',
    );
    if (base.isEmpty) continue;
    final dstPath = '${target.path}/$base';
    if (entity is Directory) {
      _copyDirectoryDartSync(entity, Directory(dstPath));
    } else if (entity is File) {
      entity.copySync(dstPath);
    }
  }
}

/// Live state and teardown handle of an Android emulator booted via
/// [AndroidEmulatorSession].
class AndroidEmulatorSession {
  /// Creates an unbooted session; call [prepare] and [boot] to start it.
  AndroidEmulatorSession({
    required this.emulatorBinary,
    required this.adbBinary,
    required this.baseTempDir,
    required this.scratchPrefix,
    required this.avdIniBuilder,
    required this.avdConfigBuilder,
    required this.runtimeEnvBuilder,
    required this.portAllocator,
    this.kvmPath = '/dev/kvm',
    this.snapshotDir,
    this.forwarding = const EnvForwarding(),
    this.avdName = 'test',
    this.apiLevel = 35,
  });

  /// Pinned Android `emulator` binary path.
  final String emulatorBinary;

  /// Pinned `adb` binary path.
  final String adbBinary;

  /// Parent directory for scratch AVD/XDG trees.
  final String baseTempDir;

  /// Prefix for the per-run scratch directory name.
  final String scratchPrefix;

  /// Builds `<avdName>.ini` content for an `avdDir`.
  final String Function({required String avdDir, String avdName, int apiLevel})
  avdIniBuilder;

  /// Builds cold-boot `config.ini` content.
  final String Function({String avdName, int apiLevel}) avdConfigBuilder;

  /// Builds the hermetic emulator/`adb` runtime environment.
  final Map<String, String> Function({
    required String sdkRoot,
    required String sysrootDir,
    required String scratchDir,
    required String avdHomeDir,
    required int adbServerPort,
    EnvForwarding forwarding,
  })
  runtimeEnvBuilder;

  /// Allocates `(adbServerPort, consolePort, adbPort)`.
  final Future<({int adbServerPort, int consolePort, int adbPort})> Function()
  portAllocator;

  /// KVM device node checked before booting.
  final String kvmPath;

  /// Optional path to a pre-saved AVD snapshot directory.
  final String? snapshotDir;

  /// Forwarded declared environment and `TZ`.
  final EnvForwarding forwarding;

  /// AVD name (`test`).
  final String avdName;

  /// Android API level (`35`).
  final int apiLevel;

  static const int _maxHeadLogLines = 150;
  static const int _maxTailLogLines = 60;
  static const int _maxAdbStartAttempts = 3;

  /// First up to 150 lines printed by the active emulator attempt.
  final List<String> emulatorLogs = <String>[];

  /// Rolling tail (up to 60 lines) printed by the active emulator attempt.
  final List<String> emulatorTail = <String>[];

  final List<int> _emulatorTailIndices = <int>[];
  int _totalEmulatorLogLines = 0;

  Directory? _scratchDir;
  Directory? _avdHomeDir;
  Directory? _avdDir;
  Map<String, String>? _runtimeEnv;
  String? _sdkRoot;
  ({int adbServerPort, int consolePort, int adbPort})? _ports;
  String? _serial;
  Process? _emulatorProcess;
  int? _emulatorExitCode;
  String? _snapshotFailureLine;
  bool _bootedFromSnapshot = false;
  bool _fellBackToColdBoot = false;
  bool _disposing = false;

  /// The serial (`emulator-<consolePort>`) once [prepare] has run.
  String get serial => _serial ?? '';

  /// Allocated `(adbServerPort, consolePort, adbPort)` once [prepare] has run.
  ({int adbServerPort, int consolePort, int adbPort}) get ports => _ports!;

  /// Hermetic runtime environment once [prepare] has run.
  Map<String, String> get runtimeEnv => _runtimeEnv!;

  /// Scratch root directory once [prepare] has run.
  Directory? get scratchDir => _scratchDir;

  /// Active emulator process once launched.
  Process? get emulatorProcess => _emulatorProcess;

  /// Exit code if the emulator already exited.
  int? get emulatorExitCode => _emulatorExitCode;

  /// Whether the running emulator booted by restoring the snapshot.
  bool get bootedFromSnapshot => _bootedFromSnapshot;

  /// Whether a snapshot attempt failed and fell back to cold boot.
  bool get fellBackToColdBoot => _fellBackToColdBoot;

  /// Records one emulator output line into the bounded head/tail log buffers.
  void recordEmulatorLogLine(String prefix, String line) {
    final formatted = '[$prefix] $line';
    final int index = _totalEmulatorLogLines++;
    if (index < _maxHeadLogLines) {
      emulatorLogs.add(formatted);
    }
    emulatorTail.add(formatted);
    _emulatorTailIndices.add(index);
    if (emulatorTail.length > _maxTailLogLines) {
      emulatorTail.removeAt(0);
      _emulatorTailIndices.removeAt(0);
    }
  }

  /// Formats [emulatorLogs] head plus [emulatorTail] for error reporting.
  String bootLogBlock() {
    final String head = emulatorLogs.join('\n');
    final tail = <String>[
      for (var i = 0; i < emulatorTail.length; i++)
        if (_emulatorTailIndices[i] >= _maxHeadLogLines) emulatorTail[i],
    ];
    return tail.isEmpty
        ? head
        : '$head\n[... last lines ...]\n${tail.join("\n")}';
  }

  /// Validates KVM/binaries, creates scratch dirs, allocates ports, and starts
  /// the hermetic `adb` server.
  Future<void> prepare({required void Function(String) verifyKvm}) async {
    verifyKvm(kvmPath);
    if (!File(emulatorBinary).existsSync()) {
      throw StateError(
        'Pinned Android emulator binary not found at "$emulatorBinary".',
      );
    }
    if (!File(adbBinary).existsSync()) {
      throw StateError('Pinned Android adb binary not found at "$adbBinary".');
    }

    final String sdkRoot = File(emulatorBinary).parent.parent.path;
    _sdkRoot = sdkRoot;

    // ignore: no_wall_clock_in_actions — per-run runtime scratch directory
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    final scratch = Directory('$baseTempDir/${scratchPrefix}_${pid}_$nowMicros')
      ..createSync(recursive: true);
    _scratchDir = scratch;

    final avdHomeDir = Directory('${scratch.path}/.android/avd')
      ..createSync(recursive: true);
    _avdHomeDir = avdHomeDir;
    final avdDir = Directory('${avdHomeDir.path}/$avdName.avd')
      ..createSync(recursive: true);
    _avdDir = avdDir;

    for (final sub in const <String>['.config', '.cache', 'xdg-runtime']) {
      Directory('${scratch.path}/$sub').createSync(recursive: true);
    }

    await _allocatePortsAndEnv();
  }

  Future<void> _allocatePortsAndEnv() async {
    final String? sdkRoot = _sdkRoot;
    final Directory? scratch = _scratchDir;
    final Directory? avdHomeDir = _avdHomeDir;
    if (sdkRoot == null || scratch == null || avdHomeDir == null) {
      throw StateError('AndroidEmulatorSession.prepare() must run first.');
    }
    final sysrootDir = '${Directory(sdkRoot).parent.path}/sysroot';
    final ({int adbPort, int adbServerPort, int consolePort}) allocated =
        await portAllocator();
    _ports = allocated;
    _serial = 'emulator-${allocated.consolePort}';
    _runtimeEnv = runtimeEnvBuilder(
      sdkRoot: sdkRoot,
      sysrootDir: sysrootDir,
      scratchDir: scratch.path,
      avdHomeDir: avdHomeDir.path,
      adbServerPort: allocated.adbServerPort,
      forwarding: forwarding,
    );
  }

  /// Starts the hermetic `adb` server on the allocated server port.
  ///
  /// Retries with freshly allocated ports and a rebuilt runtime environment
  /// when another process listens on the port or `adb` reports a port conflict
  /// (protocol fault or address already in use).
  Future<void> startAdbServer() async {
    if (_runtimeEnv == null || _ports == null) {
      throw StateError('AndroidEmulatorSession.prepare() must run first.');
    }
    final triedPorts = <int>[];
    for (var attempt = 1; attempt <= _maxAdbStartAttempts; attempt++) {
      final Map<String, String> env = _runtimeEnv!;
      final ({int adbPort, int adbServerPort, int consolePort}) allocated =
          _ports!;
      triedPorts.add(allocated.adbServerPort);
      final ProcessResult startResult = await Process.run(
        adbBinary,
        const <String>['start-server'],
        environment: env,
        includeParentEnvironment: false,
      );
      if (startResult.exitCode == 0) {
        return;
      }
      final output = '${startResult.stdout}\n${startResult.stderr}';
      final String? reason =
          _adbPortConflictReason(output) ??
          (await _isPortInUse(allocated.adbServerPort)
              ? 'port already in use'
              : null);
      if (reason == null) {
        throw StateError(
          'Failed to start hermetic adb server on port '
          '${allocated.adbServerPort}:\n'
          '${startResult.stdout}\n${startResult.stderr}',
        );
      }
      if (attempt == _maxAdbStartAttempts) {
        throw StateError(
          'Failed to start hermetic adb server after $_maxAdbStartAttempts '
          'attempts (ports tried: ${triedPorts.join(', ')}):\n'
          '${startResult.stdout}\n${startResult.stderr}',
        );
      }
      stderr.writeln(
        'android_emulator: adb server port ${allocated.adbServerPort} failed '
        '($reason); retrying with new ports '
        '(attempt ${attempt + 1}/$_maxAdbStartAttempts).',
      );
      await _allocatePortsAndEnv();
    }
  }

  /// Runs an `adb` command (without `-s`) using the session's hermetic env.
  Future<ProcessResult> runRawAdb(
    List<String> args, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final Map<String, String>? env = _runtimeEnv;
    if (env == null) {
      throw StateError('Android runtime environment not initialized.');
    }
    final Process proc = await Process.start(
      adbBinary,
      args,
      environment: env,
      includeParentEnvironment: false,
    );
    final Future<String> stdoutFuture = proc.stdout
        .transform(utf8.decoder)
        .join();
    final Future<String> stderrFuture = proc.stderr
        .transform(utf8.decoder)
        .join();
    final int exitCode = await proc.exitCode.timeout(
      timeout,
      onTimeout: () {
        proc.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    return ProcessResult(
      proc.pid,
      exitCode,
      await stdoutFuture,
      await stderrFuture,
    );
  }

  /// Runs `adb -s <serial> ...` using the session's hermetic env.
  Future<ProcessResult> runAdb(
    List<String> args, {
    Duration timeout = const Duration(seconds: 20),
  }) => runRawAdb(<String>['-s', serial, ...args], timeout: timeout);

  /// Boots the emulator: tries restoring [snapshotDir] first when set and
  /// present, syncs the guest clock on success, and automatically falls back
  /// to a clean cold boot (`-no-snapshot ... -wipe-data`) if snapshot loading
  /// fails or times out.
  Future<Duration> boot({
    required Duration bootTimeout,
    Duration? snapshotBootTimeout,
    void Function(int exitCode)? onUnexpectedExit,
    String Function(Duration)? timeoutMessageBuilder,
  }) async {
    if (_scratchDir == null || _runtimeEnv == null || _ports == null) {
      throw StateError('AndroidEmulatorSession.prepare() must run first.');
    }
    if (_disposing) return Duration.zero;
    final String? snapPath = snapshotDir;
    if (snapPath != null && snapPath.isNotEmpty) {
      final bool prepared = await _tryPrepareSnapshotAvd(snapPath);
      if (_disposing) return Duration.zero;
      if (prepared) {
        final Duration snapLimit =
            snapshotBootTimeout ??
            (bootTimeout < defaultSnapshotBootTimeout
                ? bootTimeout
                : defaultSnapshotBootTimeout);
        final ({bool ok, Duration elapsed, String? failureReason}) snapAttempt =
            await _attemptBoot(
              emulatorArgs: buildAndroidEmulatorBootArguments(
                avdName: avdName,
                consolePort: _ports!.consolePort,
                adbPort: _ports!.adbPort,
                snapshotName: androidSnapshotName,
              ),
              timeout: snapLimit,
              detectSnapshotFailure: true,
              onUnexpectedExit: null,
            );
        if (_disposing) return snapAttempt.elapsed;
        if (snapAttempt.ok) {
          _bootedFromSnapshot = true;
          await syncAndroidGuestClock(
            runAdb: runAdb,
            isDisposed: () => _disposing,
          );
          if (_disposing) return snapAttempt.elapsed;
          if (onUnexpectedExit != null && _emulatorExitCode == null) {
            unawaited(
              _emulatorProcess!.exitCode.then((int code) {
                if (!_disposing) onUnexpectedExit(code);
              }),
            );
          }
          return snapAttempt.elapsed;
        }
        _fellBackToColdBoot = true;
        stderr.writeln(
          'android_emulator: snapshot boot failed '
          '(${snapAttempt.failureReason ?? 'unknown reason'}); '
          'falling back to clean cold boot (-wipe-data).\n'
          '${bootLogBlock()}',
        );
        await _stopCurrentEmulator();
      }
    }

    if (_disposing) return Duration.zero;
    _prepareColdAvd();
    if (_disposing) return Duration.zero;
    final ({bool ok, Duration elapsed, String? failureReason}) coldAttempt =
        await _attemptBoot(
          emulatorArgs: buildAndroidEmulatorBootArguments(
            avdName: avdName,
            consolePort: _ports!.consolePort,
            adbPort: _ports!.adbPort,
          ),
          timeout: bootTimeout,
          detectSnapshotFailure: false,
          onUnexpectedExit: onUnexpectedExit,
          timeoutMessageBuilder: timeoutMessageBuilder,
        );
    if (_disposing) return coldAttempt.elapsed;
    if (!coldAttempt.ok) {
      throw StateError(
        coldAttempt.failureReason ??
            'Android emulator cold boot failed:\n${bootLogBlock()}',
      );
    }
    _bootedFromSnapshot = false;
    return coldAttempt.elapsed;
  }

  Future<bool> _tryPrepareSnapshotAvd(String snapPath) async {
    if (_disposing ||
        _avdDir == null ||
        _avdHomeDir == null ||
        _sdkRoot == null) {
      return false;
    }
    final src = Directory(snapPath);
    if (!src.existsSync()) {
      _fellBackToColdBoot = true;
      stderr.writeln(
        'android_emulator: snapshot directory "$snapPath" does not exist; '
        'falling back to cold boot.',
      );
      return false;
    }
    try {
      final Directory avdDir = _avdDir!;
      final Directory avdHomeDir = _avdHomeDir!;
      if (avdDir.existsSync()) {
        avdDir.deleteSync(recursive: true);
      }
      await copyDirectorySparseWritable(src, avdDir);
      if (_disposing) return false;
      File(
        '${avdHomeDir.path}/$avdName.ini',
      ).writeAsStringSync(avdIniBuilder(avdDir: avdDir.path));
      rewriteAvdIniFilesForRestore(
        avdDir,
        avdHomeDir: avdHomeDir.path,
        sdkRoot: _sdkRoot!,
      );
      return true;
    } on FileSystemException catch (e) {
      if (_disposing) return false;
      _fellBackToColdBoot = true;
      stderr.writeln(
        'android_emulator: failed to prepare snapshot AVD copy from '
        '"$snapPath" (${e.message}); falling back to cold boot.',
      );
      return false;
    }
  }

  void _prepareColdAvd() {
    if (_disposing || _avdDir == null || _avdHomeDir == null) return;
    final Directory avdDir = _avdDir!;
    final Directory avdHomeDir = _avdHomeDir!;
    if (avdDir.existsSync()) {
      avdDir.deleteSync(recursive: true);
    }
    avdDir.createSync(recursive: true);
    File(
      '${avdHomeDir.path}/$avdName.ini',
    ).writeAsStringSync(avdIniBuilder(avdDir: avdDir.path));
    File(
      '${avdDir.path}/config.ini',
    ).writeAsStringSync(avdConfigBuilder(avdName: avdName, apiLevel: apiLevel));
  }

  Future<({bool ok, Duration elapsed, String? failureReason})> _attemptBoot({
    required List<String> emulatorArgs,
    required Duration timeout,
    required bool detectSnapshotFailure,
    required void Function(int exitCode)? onUnexpectedExit,
    String Function(Duration)? timeoutMessageBuilder,
  }) async {
    if (_disposing || _scratchDir == null || _runtimeEnv == null) {
      return (ok: false, elapsed: Duration.zero, failureReason: 'disposed');
    }
    emulatorLogs.clear();
    emulatorTail.clear();
    _emulatorTailIndices.clear();
    _totalEmulatorLogLines = 0;
    _emulatorExitCode = null;
    _snapshotFailureLine = null;

    final Process emulator = await Process.start(
      emulatorBinary,
      emulatorArgs,
      workingDirectory: _scratchDir!.path,
      environment: _runtimeEnv,
      includeParentEnvironment: false,
    );
    if (_disposing) {
      emulator.kill(ProcessSignal.sigkill);
      await teardownQuietly(
        () => emulator.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () => 0,
        ),
      );
      return (ok: false, elapsed: Duration.zero, failureReason: 'disposed');
    }
    _emulatorProcess = emulator;

    void recordLine(String prefix, String line) {
      recordEmulatorLogLine(prefix, line);
      if (detectSnapshotFailure &&
          _snapshotFailureLine == null &&
          isSnapshotLoadFailureLine(line)) {
        _snapshotFailureLine = line;
      }
    }

    emulator.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String l) => recordLine('emu-out', l));
    emulator.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String l) => recordLine('emu-err', l));

    unawaited(
      emulator.exitCode.then((int code) {
        _emulatorExitCode = code;
        if (!_disposing && onUnexpectedExit != null) {
          onUnexpectedExit(code);
        }
      }),
    );

    final clock = Stopwatch()..start();
    // ignore: no_wall_clock_in_actions — runtime boot deadline
    final DateTime deadline = DateTime.now().add(timeout);
    var stage = 'for the device to appear on adb';
    var seen = false;
    final pollDelay = detectSnapshotFailure
        ? const Duration(milliseconds: 150)
        : const Duration(milliseconds: 500);

    // ignore: no_wall_clock_in_actions — runtime boot deadline check
    while (!_disposing && DateTime.now().isBefore(deadline)) {
      if (_emulatorExitCode != null) {
        final msg =
            'Android emulator exited prematurely with code $_emulatorExitCode '
            'before completing boot (${clock.elapsed.inSeconds}s):\n'
            '${bootLogBlock()}';
        if (detectSnapshotFailure) {
          return (
            ok: false,
            elapsed: clock.elapsed,
            failureReason: 'exited prematurely with code $_emulatorExitCode',
          );
        }
        throw StateError(msg);
      }
      if (detectSnapshotFailure && _snapshotFailureLine != null) {
        return (
          ok: false,
          elapsed: clock.elapsed,
          failureReason: _snapshotFailureLine,
        );
      }
      if (!seen) {
        final ProcessResult wait = await runAdb(const <String>[
          'wait-for-device',
        ], timeout: const Duration(seconds: 5));
        if (_disposing) break;
        seen = wait.exitCode == 0;
        if (seen) stage = 'for sys.boot_completed';
        if (!seen) {
          await Future<void>.delayed(pollDelay);
          if (_disposing) break;
          continue;
        }
      }
      final ProcessResult propResult = await runAdb(const <String>[
        'shell',
        'getprop',
        'sys.boot_completed',
      ]);
      if (_disposing) break;
      if (propResult.exitCode == 0 && '${propResult.stdout}'.trim() == '1') {
        await Future<void>.delayed(Duration.zero);
        if (_disposing) break;
        if (_emulatorExitCode == null &&
            (!detectSnapshotFailure || _snapshotFailureLine == null)) {
          return (ok: true, elapsed: clock.elapsed, failureReason: null);
        }
      }
      await Future<void>.delayed(pollDelay);
      if (_disposing) break;
    }

    if (_disposing) {
      return (ok: false, elapsed: clock.elapsed, failureReason: 'disposed');
    }
    if (detectSnapshotFailure) {
      return (
        ok: false,
        elapsed: clock.elapsed,
        failureReason: 'timed out after ${timeout.inSeconds}s waiting $stage',
      );
    }
    final String timeoutMsg =
        timeoutMessageBuilder?.call(timeout) ??
        'Timed out after ${timeout.inSeconds}s waiting $stage on Android '
            'emulator ($serial) to finish booting:\n${bootLogBlock()}';
    throw TimeoutException(timeoutMsg, timeout);
  }

  Future<void> _stopCurrentEmulator() async {
    final Process? proc = _emulatorProcess;
    _emulatorProcess = null;
    if (proc == null) return;
    if (_emulatorExitCode == null) {
      proc.kill(ProcessSignal.sigkill);
      await teardownQuietly(
        () => proc.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () => 0,
        ),
      );
    }
  }

  /// Kills the running emulator process, shuts down the hermetic `adb` server,
  /// and deletes the scratch directory.
  Future<void> dispose({bool killAdbServer = true}) async {
    _disposing = true;
    await _stopCurrentEmulator();

    final Map<String, String>? env = _runtimeEnv;
    _runtimeEnv = null;
    if (killAdbServer && env != null && File(adbBinary).existsSync()) {
      await teardownQuietly(() async {
        final Process killProc = await Process.start(
          adbBinary,
          const <String>['kill-server'],
          environment: env,
          includeParentEnvironment: false,
        );
        await killProc.exitCode.timeout(
          const Duration(seconds: 3),
          onTimeout: () {
            killProc.kill(ProcessSignal.sigkill);
            return 0;
          },
        );
      });
    }

    final Directory? dir = _scratchDir;
    _scratchDir = null;
    if (dir != null && dir.existsSync()) {
      cleanupQuietly(() => dir.deleteSync(recursive: true));
    }
  }
}

String? _adbPortConflictReason(String output) {
  final String lower = output.toLowerCase();
  if (lower.contains('protocol fault')) return 'protocol fault';
  if (lower.contains('address already in use') ||
      lower.contains('eaddrinuse') ||
      lower.contains('only one usage of each socket address') ||
      lower.contains('could not install *smartsocket* listener')) {
    return 'address already in use';
  }
  return null;
}

Future<bool> _isPortInUse(int port) async {
  ServerSocket? probe;
  try {
    probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await probe.close();
    return false;
  } on SocketException {
    return true;
  }
}
