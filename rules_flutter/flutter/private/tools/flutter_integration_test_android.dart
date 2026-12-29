/// Android emulator launcher for `flutter_integration_test`.
library;

import 'dart:async';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

import 'android_emulator_boot.dart';
import 'flutter_integration_test_launcher.dart';
import 'test_support.dart';

export 'flutter_integration_test_launcher.dart'
    show
        DiscoveryFacts,
        DiscoveryPorts,
        DiscoveryProbe,
        ProcFacts,
        buildDiscoveryDiagnostics,
        collectDiscoveryDiagnostics,
        decorateDiscoveryFailure,
        isDiscoveryFailure;

/// Builds the Android launcher: the APK on a hermetic emulator via `adb`.
AndroidPlatformLauncher androidLauncherFromEnv(
  Map<String, String> env,
  Runfiles r,
) {
  final String? apkKey = env['FLUTTER_INTEGRATION_TEST_ANDROID_APK'];
  final String? packageName = env['FLUTTER_INTEGRATION_TEST_ANDROID_PACKAGE'];
  final String? emulatorKey = env['FLUTTER_INTEGRATION_TEST_ANDROID_EMULATOR'];
  final String? adbKey = env['FLUTTER_INTEGRATION_TEST_ANDROID_ADB'];
  if (apkKey == null || apkKey.isEmpty) {
    throw const FormatException(
      'FLUTTER_INTEGRATION_TEST_ANDROID_APK must be set for platform="android".',
    );
  }
  if (packageName == null || packageName.isEmpty) {
    throw const FormatException(
      'FLUTTER_INTEGRATION_TEST_ANDROID_PACKAGE must be set for platform="android".',
    );
  }
  if (emulatorKey == null || emulatorKey.isEmpty) {
    throw const FormatException(
      'FLUTTER_INTEGRATION_TEST_ANDROID_EMULATOR must be set for platform="android".',
    );
  }
  if (adbKey == null || adbKey.isEmpty) {
    throw const FormatException(
      'FLUTTER_INTEGRATION_TEST_ANDROID_ADB must be set for platform="android".',
    );
  }
  final String apkPath = r.rlocation(apkKey);
  final String emulatorBinary = r.rlocation(emulatorKey);
  final String adbBinary = r.rlocation(adbKey);
  final String? snapshotKey = env['FLUTTER_INTEGRATION_TEST_ANDROID_SNAPSHOT'];
  final String? snapshotDir = (snapshotKey == null || snapshotKey.isEmpty)
      ? null
      : r.rlocation(snapshotKey);
  final String kvmPath = env['FLUTTER_INTEGRATION_TEST_KVM_PATH'] ?? '/dev/kvm';
  return AndroidPlatformLauncher(
    bootTimeout: androidBootTimeout(env),
    bootReportPath: env['FLUTTER_INTEGRATION_TEST_ANDROID_BOOT_REPORT'],
    apkPath: apkPath,
    packageName: packageName,
    emulatorBinary: emulatorBinary,
    adbBinary: adbBinary,
    baseTempDir: env['TEST_TMPDIR'] ?? Directory.systemTemp.path,
    kvmPath: kvmPath,
    snapshotDir: snapshotDir,
  );
}

/// The most the emulator may take to boot: `FLUTTER_INTEGRATION_TEST_ANDROID_BOOT_TIMEOUT` in
/// seconds, else [defaultAndroidBootTimeout]. A boot is polled, so a long limit costs nothing
/// when the emulator is up in a minute and only bounds a boot that never finishes.
Duration androidBootTimeout(Map<String, String> env) {
  final String? raw = env['FLUTTER_INTEGRATION_TEST_ANDROID_BOOT_TIMEOUT'];
  if (raw == null || raw.isEmpty) return defaultAndroidBootTimeout;
  final int? seconds = int.tryParse(raw);
  if (seconds == null || seconds < 30) {
    throw FormatException(
      'FLUTTER_INTEGRATION_TEST_ANDROID_BOOT_TIMEOUT must be a number of seconds of at least 30, '
      'got "$raw".',
    );
  }
  return Duration(seconds: seconds);
}

/// The boot limit when nothing sets one: boots measured at a host load of 40-70 on a 10-core slot took
/// 72-158 s (CI-AND3), so 300 s is twice the slowest and a boot that never finishes still fails.
const Duration defaultAndroidBootTimeout = Duration(seconds: 300);

/// Verifies that [kvmPath] (normally `/dev/kvm`) exists and is both readable
/// and writable by the current process.
///
/// Throws a [StateError] with an actionable message when `/dev/kvm` is missing
/// or inaccessible so the test fails immediately rather than hanging or
/// silently skipping. On any [system] but Linux it says that no setting helps.
void verifyKvmAvailable(String kvmPath, {String? system}) {
  RandomAccessFile? reader;
  RandomAccessFile? writer;
  try {
    reader = File(kvmPath).openSync(mode: FileMode.read);
    writer = File(kvmPath).openSync(mode: FileMode.writeOnlyAppend);
  } on FileSystemException catch (e) {
    final String? other = switch (system ?? Platform.operatingSystem) {
      'windows' => 'Windows',
      'macos' => 'macOS',
      _ => null,
    };
    if (other != null) {
      throw StateError(
        '$other cannot run Android emulator tests of rules_flutter: their '
        'emulator needs the KVM device ("$kvmPath"), which only Linux has. '
        'Run this test on a Linux machine.',
      );
    }
    final int? osCode = e.osError?.errorCode;
    if (osCode == 2) {
      throw StateError(
        'KVM device not found at "$kvmPath". Android integration tests '
        'require hardware virtualization (/dev/kvm). Enable KVM on the host '
        '(e.g. `KERNEL=="kvm", GROUP="kvm", MODE="0666", '
        'OPTIONS+="static_node=kvm"` in `/etc/udev/rules.d/99-kvm4all.rules`).',
      );
    }
    throw StateError(
      'KVM device "$kvmPath" is not readable and writable '
      '(${e.osError?.message ?? e.message}). Ensure the current user has '
      'read/write permission to "$kvmPath" (e.g. `MODE="0666"` in '
      '`/etc/udev/rules.d/99-kvm4all.rules` or membership in the `kvm` group).',
    );
  } finally {
    cleanupQuietly(() => reader?.closeSync());
    cleanupQuietly(() => writer?.closeSync());
  }
}

/// Builds the hermetic environment for the pinned Android `emulator` and `adb`
/// binaries.
///
/// Restricts `PATH` exclusively to the pinned `platform-tools` and `emulator`
/// directories and `LD_LIBRARY_PATH` to the pinned emulator and Debian sysroot
/// library directories so no host SDK, emulator, adb, or non-glibc shared
/// library is ever loaded.
Map<String, String> buildAndroidRuntimeEnvironment({
  required String sdkRoot,
  required String sysrootDir,
  required String scratchDir,
  required String avdHomeDir,
  required int adbServerPort,
  EnvForwarding forwarding = const EnvForwarding(),
}) {
  final libDirs = <String>[
    '$sdkRoot/emulator/lib64',
    '$sdkRoot/emulator/lib64/gles_swiftshader',
    '$sysrootDir/usr/lib/x86_64-linux-gnu',
    '$sysrootDir/lib/x86_64-linux-gnu',
  ];

  final ({
    Map<String, String> declared,
    String? fontconfigFile,
    String timeZone,
  })
  resolved = resolveForwarding(forwarding);

  final result = <String, String>{
    'PATH': '$sdkRoot/platform-tools:$sdkRoot/emulator',
    'LD_LIBRARY_PATH': libDirs.join(':'),
    'HOME': scratchDir,
    'TMPDIR': scratchDir,
    'USER': 'android',
    'LOGNAME': 'android',
    'ANDROID_SDK_ROOT': sdkRoot,
    'ANDROID_HOME': sdkRoot,
    'ANDROID_AVD_HOME': avdHomeDir,
    'ANDROID_EMULATOR_HOME': '$scratchDir/.android',
    'ANDROID_USER_HOME': '$scratchDir/.android',
    'ANDROID_ADB_SERVER_PORT': '$adbServerPort',
    'ADB_VENDOR_KEYS': '$scratchDir/.android',
    'XDG_CONFIG_HOME': '$scratchDir/.config',
    'XDG_CACHE_HOME': '$scratchDir/.cache',
    'XDG_RUNTIME_DIR': '$scratchDir/xdg-runtime',
    'TZ': resolved.timeZone,
  };
  result.addAll(resolved.declared);
  result['TZ'] = resolved.timeZone;
  return result;
}

/// Generates the top-level `<avdName>.ini` file pointing the emulator at
/// [avdDir].
String buildAndroidAvdIniContent({
  required String avdDir,
  String avdName = 'test',
  int apiLevel = 35,
}) =>
    'avd.ini.encoding=UTF-8\n'
    'path=$avdDir\n'
    'path.rel=avd/$avdName.avd\n'
    'target=android-$apiLevel\n';

/// Generates the `config.ini` for a fresh, headless `aosp_atd` `x86_64` AVD.
String buildAndroidAvdConfigContent({
  String avdName = 'test',
  int apiLevel = 35,
}) =>
    'AvdId=$avdName\n'
    'PlayStore.enabled=false\n'
    'abi.type=x86_64\n'
    'avd.ini.displayname=$avdName\n'
    'avd.ini.encoding=UTF-8\n'
    'disk.dataPartition.size=4096M\n'
    'fastboot.chosenSnapshotFile=\n'
    'fastboot.forceChosenSnapshotBoot=no\n'
    'fastboot.forceColdBoot=yes\n'
    'fastboot.forceFastBoot=no\n'
    'hw.accelerometer=yes\n'
    'hw.arc=false\n'
    'hw.audioInput=no\n'
    'hw.audioOutput=no\n'
    'hw.battery=yes\n'
    'hw.camera.back=none\n'
    'hw.camera.front=none\n'
    'hw.cpu.arch=x86_64\n'
    'hw.cpu.ncore=4\n'
    'hw.dPad=no\n'
    'hw.gps=no\n'
    'hw.gpu.enabled=yes\n'
    'hw.gpu.mode=swiftshader_indirect\n'
    'hw.initialOrientation=Portrait\n'
    'hw.keyboard=yes\n'
    'hw.lcd.density=160\n'
    'hw.lcd.height=800\n'
    'hw.lcd.width=480\n'
    'hw.mainKeys=no\n'
    'hw.ramSize=2048\n'
    'hw.sdCard=no\n'
    'hw.sensors.orientation=yes\n'
    'hw.sensors.proximity=yes\n'
    'hw.trackBall=no\n'
    'image.sysdir.1=system-images/android-$apiLevel/aosp_atd/x86_64/\n'
    'runtime.network.latency=none\n'
    'runtime.network.speed=full\n'
    'showDeviceFrame=no\n'
    'tag.display=AOSP ATD\n'
    'tag.id=aosp_atd\n'
    'vm.heapSize=256\n';

/// Builds the command-line flags passed to the hermetic Android `emulator`.
List<String> buildAndroidEmulatorArguments({
  required String avdName,
  required int consolePort,
  required int adbPort,
  String? snapshotName,
  bool coldBoot = true,
}) => buildAndroidEmulatorBootArguments(
  avdName: avdName,
  consolePort: consolePort,
  adbPort: adbPort,
  snapshotName: snapshotName,
  coldBoot: coldBoot,
);

/// Allocates a free `(consolePort, adbPort)` pair in `adb`'s local transport
/// discovery range (`5554..5680`) and an ephemeral `adbServerPort`.
Future<({int adbServerPort, int consolePort, int adbPort})>
allocateAndroidEmulatorPorts() async {
  final ServerSocket adbServerSocket = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int adbServerPort = adbServerSocket.port;
  await adbServerSocket.close();

  const minConsolePort = 5554;
  const maxPairs = 64;
  final int startOffset = pid % maxPairs;
  for (var i = 0; i < maxPairs; i++) {
    final int idx = (startOffset + i) % maxPairs;
    final int candidateConsole = minConsolePort + idx * 2;
    final int candidateAdb = candidateConsole + 1;
    if (candidateConsole == adbServerPort || candidateAdb == adbServerPort) {
      continue;
    }
    ServerSocket? s1;
    ServerSocket? s2;
    try {
      s1 = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        candidateConsole,
      );
      s2 = await ServerSocket.bind(InternetAddress.loopbackIPv4, candidateAdb);
      await s1.close();
      await s2.close();
      return (
        adbServerPort: adbServerPort,
        consolePort: candidateConsole,
        adbPort: candidateAdb,
      );
    } on SocketException {
      // A half-bound probe pair must not leak sockets into the next attempt.
      await teardownQuietly(() async => await s1?.close());
      await teardownQuietly(() async => await s2?.close());
    }
  }
  throw StateError(
    'Could not find a free (consolePort, adbPort) pair in 5554..5681 for the '
    'Android emulator.',
  );
}

/// Parses the `<package>/<activity>` component from `cmd package
/// resolve-activity --brief` [output], falling back to `FlutterActivity` under
/// [packageName] when none is reported.
String parseLauncherComponent(String output, String packageName) {
  for (final String raw in output.split('\n').reversed) {
    final String line = raw.trim();
    if (line.isEmpty || line.contains(' ') || !line.contains('/')) continue;
    return line;
  }
  return '$packageName/io.flutter.embedding.android.FlutterActivity';
}

/// Boots a hermetic, pinned headless Android `x86_64` emulator accelerated with
/// KVM, installs the built integration test APK, forwards the harness WebSocket
/// port via `adb reverse`, and launches the app's launcher activity.
class AndroidPlatformLauncher implements PlatformLauncher {
  AndroidPlatformLauncher({
    required this.apkPath,
    required this.packageName,
    required this.emulatorBinary,
    required this.adbBinary,
    required this.baseTempDir,
    this.kvmPath = '/dev/kvm',
    this.bootTimeout = defaultAndroidBootTimeout,
    this.bootReportPath,
    this.snapshotDir,
  });

  /// APK installed on the emulator for the run.
  final String apkPath;

  /// Application ID the APK is installed and launched under.
  final String packageName;

  /// Pinned emulator binary backing the headless AVD.
  final String emulatorBinary;

  /// Pinned `adb` binary driving the emulator.
  final String adbBinary;

  /// Scratch parent for the AVD home and XDG homes.
  final String baseTempDir;

  /// KVM device passed through to the emulator.
  final String kvmPath;

  /// How long the emulator may take to boot before the run fails.
  final Duration bootTimeout;

  /// A file each boot appends one line to (`<seconds> s boot <package>`), for a CI summary.
  final String? bootReportPath;

  /// Optional pre-saved AVD snapshot directory for fast boot.
  final String? snapshotDir;

  AndroidEmulatorSession? _bootSession;
  Process? _logcatProcess;
  Timer? _watchdogTimer;
  bool _disposing = false;

  @override
  String get platformName => 'android';

  @override
  String get suiteRuntime => 'vm';

  @override
  String get suiteCompiler => 'kernel';

  /// Prints the boot time and appends it to [bootReportPath].
  void _reportBoot(Duration took, {required bool fromSnapshot}) {
    final line =
        '${took.inSeconds} s boot $packageName${fromSnapshot ? ' (snapshot)' : ''}';
    stderr.writeln(
      'flutter_integration_test: Android emulator booted in $line',
    );
    final String? path = bootReportPath;
    if (path == null || path.isEmpty) return;
    try {
      File(path).writeAsStringSync('$line\n', mode: FileMode.append);
    } on FileSystemException catch (e) {
      stderr.writeln(
        'flutter_integration_test: cannot write the boot report $path: ${e.message}',
      );
    }
  }

  /// Forwards the harness port into the emulator over `adb reverse`, so the
  /// app can dial `ws://127.0.0.1:<harnessPort>/…` (and the fallback 38427).
  Future<void> _forwardHarnessPorts(String serial, int harnessPort) async {
    for (final remotePort in <int>{harnessPort, 38427}) {
      final ProcessResult rev = await _runAdb(serial, <String>[
        'reverse',
        'tcp:$remotePort',
        'tcp:$harnessPort',
      ]);
      if (rev.exitCode != 0) {
        throw StateError(
          'adb reverse tcp:$remotePort tcp:$harnessPort failed on $serial:\n'
          '${rev.stdout}\n${rev.stderr}',
        );
      }
    }
  }

  /// Installs the built integration test APK on the booted emulator.
  Future<void> _installApk(String serial) async {
    final ProcessResult installResult = await _runAdb(serial, <String>[
      'install',
      '-r',
      apkPath,
    ], timeout: const Duration(seconds: 90));
    if (installResult.exitCode != 0) {
      throw StateError(
        'adb install -r "$apkPath" failed on $serial '
        '(exit ${installResult.exitCode}):\n'
        '${installResult.stdout}\n${installResult.stderr}',
      );
    }
  }

  /// Aligns the device timezone with the test's TZ so the app observes it.
  Future<void> _configureDeviceTimezone(String serial) async {
    final String deviceTz = Platform.environment['TZ'] ?? 'UTC';
    await _runAdb(serial, <String>[
      'shell',
      'settings',
      'put',
      'global',
      'time_zone',
      deviceTz,
    ]);
    await _runAdb(serial, <String>[
      'shell',
      'setprop',
      'persist.sys.timezone',
      deviceTz,
    ]);
  }

  /// Launches the app's launcher activity (the `MainActivity` of the app's
  /// own Android project, a `FlutterActivity`) with the harness URL as its
  /// entrypoint args. Returns the harness URL the app dials.
  Future<String> _startFlutterActivity(String serial, String harnessUrl) async {
    final ProcessResult resolved = await _runAdb(serial, <String>[
      'shell',
      'cmd',
      'package',
      'resolve-activity',
      '--brief',
      '-c',
      'android.intent.category.LAUNCHER',
      packageName,
    ], timeout: const Duration(seconds: 45));
    final String component = parseLauncherComponent(
      resolved.exitCode == 0 ? '${resolved.stdout}' : '',
      packageName,
    );
    final ProcessResult startResult = await _runAdb(serial, <String>[
      'shell',
      'am',
      'start',
      '-W',
      '-n',
      component,
      '--esal',
      'dart_entrypoint_args',
      harnessUrl,
    ], timeout: const Duration(seconds: 45));
    final startOutput = '${startResult.stdout}\n${startResult.stderr}';
    if (startResult.exitCode != 0 ||
        startOutput.contains('Error:') ||
        startOutput.contains('Exception')) {
      throw StateError(
        'Failed to start $component on $serial:\n'
        '$startOutput',
      );
    }
    return harnessUrl;
  }

  /// Tails the app's logcat and arms the crash watchdog. The returned
  /// process stands in for the target: when it dies, the run ends.
  Future<Process> _startLogcat(
    String serial,
    Map<String, String> runtimeEnv,
  ) async {
    final Process logcat = await Process.start(
      adbBinary,
      <String>[
        '-s',
        serial,
        'logcat',
        '-v',
        'time',
        'flutter:V',
        'DartVM:V',
        'AndroidRuntime:E',
        'ActivityManager:W',
        'DEBUG:V',
        'libc:F',
        '*:S',
      ],
      environment: runtimeEnv,
      includeParentEnvironment: false,
    );
    _logcatProcess = logcat;

    _startWatchdog(serial);
    return logcat;
  }

  @override
  Future<Process> startTarget(HarnessBinding binding) async {
    if (!File(apkPath).existsSync()) {
      throw StateError('Built Android APK not found at "$apkPath".');
    }

    final Map<String, String> declaredEnv = decodeDeclaredEnv(
      Platform.environment['FLUTTER_INTEGRATION_TEST_DECLARED_ENV'],
    );
    final String? tz = Platform.environment['TZ'];
    final bootSession = AndroidEmulatorSession(
      emulatorBinary: emulatorBinary,
      adbBinary: adbBinary,
      baseTempDir: baseTempDir,
      scratchPrefix: 'android_integration',
      kvmPath: kvmPath,
      snapshotDir: snapshotDir,
      forwarding: EnvForwarding(env: declaredEnv, tz: tz),
      avdIniBuilder: buildAndroidAvdIniContent,
      avdConfigBuilder: buildAndroidAvdConfigContent,
      runtimeEnvBuilder: buildAndroidRuntimeEnvironment,
      portAllocator: allocateAndroidEmulatorPorts,
    );
    _bootSession = bootSession;
    await bootSession.prepare(verifyKvm: verifyKvmAvailable);
    await bootSession.startAdbServer();

    final String serial = bootSession.serial;
    await _guardDiscovery(
      serial,
      () => _bootAndLaunch(bootSession, binding),
      () => (
        adb: adbBinary,
        env: bootSession.runtimeEnv,
        tmp: baseTempDir,
        ports: (
          console: bootSession.ports.consolePort,
          adb: bootSession.ports.adbPort,
          server: bootSession.ports.adbServerPort,
          log: bootSession.emulatorLogs.where(isPortLine).toList(),
        ),
        emuPid: bootSession.emulatorProcess?.pid ?? -1,
      ),
    );
    return _startLogcat(serial, bootSession.runtimeEnv);
  }

  /// Boots the emulator (from snapshot when available, with cold-boot
  /// fallback), installs the APK, and starts the activity.
  Future<void> _bootAndLaunch(
    AndroidEmulatorSession bootSession,
    HarnessBinding binding,
  ) async {
    final Duration took = await bootSession.boot(
      bootTimeout: bootTimeout,
      onUnexpectedExit: (_) {
        if (!_disposing) {
          _logcatProcess?.kill(ProcessSignal.sigkill);
        }
      },
      timeoutMessageBuilder: (Duration limit) =>
          'Timed out after ${limit.inSeconds}s waiting on Android '
          'emulator (${bootSession.serial}) to finish booting (set '
          'FLUTTER_INTEGRATION_TEST_ANDROID_BOOT_TIMEOUT to give it longer):\n'
          '${bootSession.bootLogBlock()}',
    );
    _reportBoot(took, fromSnapshot: bootSession.bootedFromSnapshot);
    final String serial = bootSession.serial;
    await _forwardHarnessPorts(serial, binding.port);
    await _installApk(serial);
    await _configureDeviceTimezone(serial);

    // Clear logcat buffers prior to launching the activity.
    await _runAdb(serial, const <String>['logcat', '-b', 'all', '-c']);

    await _startFlutterActivity(serial, binding.url);
  }

  /// Runs [body]; a discovery failure (boot timeout or `device 'serial' not
  /// found`) is rethrown with the diagnostic block of [probe] appended.
  Future<void> _guardDiscovery(
    String serial,
    Future<void> Function() body,
    DiscoveryProbe Function() probe,
  ) async {
    try {
      await body();
    } on Object catch (e, st) {
      if (!isDiscoveryFailure(e, serial)) rethrow;
      final String block = await collectDiscoveryDiagnostics(probe());
      Error.throwWithStackTrace(decorateDiscoveryFailure(e, block), st);
    }
  }

  void _startWatchdog(String serial) {
    var checkInFlight = false;
    var sawRunningPid = false;
    final launchedAt = DateTime.now();

    _watchdogTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (_disposing || checkInFlight) return;
      checkInFlight = true;
      try {
        final ProcessResult crashResult = await _runAdb(serial, const <String>[
          'logcat',
          '-b',
          'crash',
          '-d',
        ], timeout: const Duration(seconds: 5));
        final String crashOut = '${crashResult.stdout}'.trim();
        if (crashOut.isNotEmpty &&
            (crashOut.contains(packageName) ||
                crashOut.contains('FATAL EXCEPTION') ||
                crashOut.contains('Build fingerprint:'))) {
          stderr.writeln(
            'flutter_integration_test: Android crash detected for '
            '$packageName:\n$crashOut',
          );
          _logcatProcess?.kill(ProcessSignal.sigkill);
          return;
        }

        final ProcessResult pidResult = await _runAdb(serial, <String>[
          'shell',
          'pidof',
          packageName,
        ], timeout: const Duration(seconds: 5));
        final String pidOut = '${pidResult.stdout}'.trim();
        if (pidResult.exitCode == 0 && pidOut.isNotEmpty) {
          sawRunningPid = true;
        } else if (sawRunningPid ||
            DateTime.now().difference(launchedAt) >
                const Duration(seconds: 10)) {
          if (!_disposing) {
            _logcatProcess?.kill(ProcessSignal.sigkill);
          }
        }
      } on IOException {
        // Ignore transient adb errors during teardown.
      } on StateError {
        // Ignore races with dispose() clearing the runtime environment.
      } finally {
        checkInFlight = false;
      }
    });
  }

  Future<ProcessResult> _runAdb(
    String serial,
    List<String> args, {
    Duration timeout = const Duration(seconds: 20),
  }) {
    final AndroidEmulatorSession? session = _bootSession;
    if (session == null) {
      throw StateError('Android runtime environment not initialized.');
    }
    return session.runRawAdb(<String>['-s', serial, ...args], timeout: timeout);
  }

  @override
  Future<void> handleHttpRequest(HttpRequest request) async {
    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }

  @override
  Future<void> dispose() async {
    _disposing = true;
    _watchdogTimer?.cancel();
    _watchdogTimer = null;

    final Process? logcat = _logcatProcess;
    _logcatProcess = null;
    if (logcat != null) {
      logcat.kill(ProcessSignal.sigkill);
      await teardownQuietly(
        () => logcat.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () => 0,
        ),
      );
    }

    final AndroidEmulatorSession? session = _bootSession;
    _bootSession = null;
    if (session != null) {
      await session.dispose();
    }
  }
}
