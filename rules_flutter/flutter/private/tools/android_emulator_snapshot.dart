/// Builds a reusable, relocatable AVD snapshot directory for the pinned
/// headless Android emulator.
///
/// Boots the emulator once without `-wipe-data`, saves snapshot `rdf`, cleanly
/// shuts down the emulator, removes lock files, rewrites absolute build-time
/// paths in all `.ini` files to placeholders, and writes the AVD tree to
/// `--out`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'android_emulator_boot.dart';
import 'flutter_integration_test_android.dart';
import 'test_support.dart';

/// CLI entry point for the `android_emulator_snapshot` Bazel action.
Future<void> main(List<String> args) async {
  final ({
    String adbPath,
    String emulatorPath,
    String kvmPath,
    String outDir,
  })
  parsed = parseSnapshotArgs(args);
  await buildAndroidEmulatorSnapshot(
    emulatorPath: parsed.emulatorPath,
    adbPath: parsed.adbPath,
    outDirPath: parsed.outDir,
    kvmPath: parsed.kvmPath,
  );
}

/// Parses `--emulator`, `--adb`, `--out`, and optional `--kvm` CLI flags.
({String emulatorPath, String adbPath, String outDir, String kvmPath})
parseSnapshotArgs(List<String> args) {
  String? emulator;
  String? adb;
  String? out;
  var kvm = '/dev/kvm';
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--emulator' && i + 1 < args.length) {
      emulator = args[++i];
    } else if (arg == '--adb' && i + 1 < args.length) {
      adb = args[++i];
    } else if (arg == '--out' && i + 1 < args.length) {
      out = args[++i];
    } else if (arg == '--kvm' && i + 1 < args.length) {
      kvm = args[++i];
    } else {
      throw ArgumentError('Unexpected argument: $arg');
    }
  }
  if (emulator == null || emulator.isEmpty) {
    throw ArgumentError('Missing required --emulator argument.');
  }
  if (adb == null || adb.isEmpty) {
    throw ArgumentError('Missing required --adb argument.');
  }
  if (out == null || out.isEmpty) {
    throw ArgumentError('Missing required --out argument.');
  }
  if (kvm.isEmpty) {
    throw ArgumentError('Argument --kvm must not be empty.');
  }
  return (emulatorPath: emulator, adbPath: adb, outDir: out, kvmPath: kvm);
}

/// Boots the pinned headless Android emulator once and saves a relocatable
/// `rdf` AVD snapshot tree to [outDirPath].
Future<void> buildAndroidEmulatorSnapshot({
  required String emulatorPath,
  required String adbPath,
  required String outDirPath,
  String kvmPath = '/dev/kvm',
  Duration bootTimeout = defaultAndroidBootTimeout,
}) async {
  verifyKvmAvailable(kvmPath);

  final File emulatorFile = File(emulatorPath).absolute;
  final File adbFile = File(adbPath).absolute;
  if (!emulatorFile.existsSync()) {
    throw StateError(
      'Pinned Android emulator binary not found at "${emulatorFile.path}".',
    );
  }
  if (!adbFile.existsSync()) {
    throw StateError(
      'Pinned Android adb binary not found at "${adbFile.path}".',
    );
  }

  final String rawSdkRoot = emulatorFile.parent.parent.path;
  final String resolvedSdkRoot = Directory(
    rawSdkRoot,
  ).resolveSymbolicLinksSync();
  final sysrootDir =
      Directory('${Directory(resolvedSdkRoot).parent.path}/sysroot')
          .existsSync()
      ? '${Directory(resolvedSdkRoot).parent.path}/sysroot'
      : '${Directory(rawSdkRoot).parent.path}/sysroot';

  // ignore: no_wall_clock_in_actions — unsandboxed local action needs short /tmp path for Unix sockets
  final Directory workDir = Directory.systemTemp.createTempSync(
    'android_avd_snap_',
  );

  Process? emulatorProcess;
  Map<String, String>? runtimeEnv;
  final signalSubs = <StreamSubscription<ProcessSignal>>[];
  var exitingOnSignal = false;

  void cleanupSyncOnSignal() {
    emulatorProcess?.kill(ProcessSignal.sigkill);
    emulatorProcess = null;
    final env = runtimeEnv;
    runtimeEnv = null;
    if (env != null) {
      try {
        Process.runSync(
          adbFile.path,
          const <String>['kill-server'],
          environment: env,
          includeParentEnvironment: false,
        );
      } on IOException catch (_) {
        // Best-effort adb server shutdown during signal cleanup.
      }
    }
    cleanupQuietly(() {
      if (workDir.existsSync()) {
        workDir.deleteSync(recursive: true);
      }
    });
  }

  void handleTerminationSignal(ProcessSignal signal) {
    if (exitingOnSignal) return;
    exitingOnSignal = true;
    cleanupSyncOnSignal();
    exit(signal == ProcessSignal.sigint ? 130 : 143);
  }

  if (!Platform.isWindows) {
    signalSubs.add(
      ProcessSignal.sigterm.watch().listen(handleTerminationSignal),
    );
    signalSubs.add(
      ProcessSignal.sigint.watch().listen(handleTerminationSignal),
    );
  }

  try {
    final avdHomeDir = Directory('${workDir.path}/.android/avd')
      ..createSync(recursive: true);
    final avdDir = Directory('${avdHomeDir.path}/test.avd')
      ..createSync(recursive: true);
    for (final sub in const <String>['.config', '.cache', 'xdg-runtime']) {
      Directory('${workDir.path}/$sub').createSync(recursive: true);
    }

    File(
      '${avdHomeDir.path}/test.ini',
    ).writeAsStringSync(buildAndroidAvdIniContent(avdDir: avdDir.path));
    File('${avdDir.path}/config.ini').writeAsStringSync(
      buildAndroidSnapshotAvdConfigContent(buildAndroidAvdConfigContent()),
    );

    final ({int adbPort, int adbServerPort, int consolePort}) ports =
        await allocateAndroidEmulatorPorts();
    final Map<String, String> env = buildAndroidRuntimeEnvironment(
      sdkRoot: resolvedSdkRoot,
      sysrootDir: sysrootDir,
      scratchDir: workDir.path,
      avdHomeDir: avdHomeDir.path,
      adbServerPort: ports.adbServerPort,
    );
    runtimeEnv = env;
    final serial = 'emulator-${ports.consolePort}';

    final ProcessResult startServer = await Process.run(
      adbFile.path,
      const <String>['start-server'],
      environment: env,
      includeParentEnvironment: false,
    );
    if (startServer.exitCode != 0) {
      throw StateError(
        'Failed to start adb server for snapshot build:\n'
        '${startServer.stdout}\n${startServer.stderr}',
      );
    }

    final List<String> emuArgs = buildAndroidEmulatorBootArguments(
      avdName: 'test',
      consolePort: ports.consolePort,
      adbPort: ports.adbPort,
      coldBoot: false,
    );
    final logs = <String>[];
    final Process emu = await Process.start(
      emulatorFile.path,
      emuArgs,
      workingDirectory: workDir.path,
      environment: env,
      includeParentEnvironment: false,
    );
    emulatorProcess = emu;

    int? emuExitCode;
    void record(String prefix, String line) {
      if (logs.length < 150) logs.add('[$prefix] $line');
    }

    emu.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String l) => record('emu-out', l));
    emu.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String l) => record('emu-err', l));
    unawaited(emu.exitCode.then((int code) => emuExitCode = code));

    Future<ProcessResult> runAdb(
      List<String> adbArgs, {
      Duration timeout = const Duration(seconds: 20),
    }) async {
      final Process p = await Process.start(
        adbFile.path,
        <String>['-s', serial, ...adbArgs],
        environment: env,
        includeParentEnvironment: false,
      );
      final Future<String> out = p.stdout.transform(utf8.decoder).join();
      final Future<String> err = p.stderr.transform(utf8.decoder).join();
      final int code = await p.exitCode.timeout(
        timeout,
        onTimeout: () {
          p.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      return ProcessResult(p.pid, code, await out, await err);
    }

    // ignore: no_wall_clock_in_actions — runtime boot deadline for unsandboxed local action
    final DateTime deadline = DateTime.now().add(bootTimeout);
    var seen = false;
    var booted = false;
    // ignore: no_wall_clock_in_actions — runtime boot deadline check
    while (DateTime.now().isBefore(deadline)) {
      if (emuExitCode != null) {
        throw StateError(
          'Emulator exited prematurely ($emuExitCode) while building snapshot:\n'
          '${logs.join('\n')}',
        );
      }
      if (!seen) {
        final ProcessResult w = await runAdb(const <String>[
          'wait-for-device',
        ], timeout: const Duration(seconds: 5));
        seen = w.exitCode == 0;
        if (!seen) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
      }
      final ProcessResult prop = await runAdb(const <String>[
        'shell',
        'getprop',
        'sys.boot_completed',
      ]);
      if (prop.exitCode == 0 && '${prop.stdout}'.trim() == '1') {
        booted = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (!booted) {
      throw TimeoutException(
        'Timed out after ${bootTimeout.inSeconds}s booting emulator for '
        'snapshot build:\n${logs.join('\n')}',
        bootTimeout,
      );
    }

    // Allow background system services to settle before freezing VM state.
    await Future<void>.delayed(const Duration(seconds: 5));

    final ProcessResult saveResult = await runAdb(<String>[
      'emu',
      'avd',
      'snapshot',
      'save',
      androidSnapshotName,
    ], timeout: const Duration(seconds: 180));
    final saveOut = '${saveResult.stdout}\n${saveResult.stderr}';
    if (saveResult.exitCode != 0 || saveOut.contains('KO:')) {
      throw StateError(
        'Failed to save AVD snapshot "$androidSnapshotName" '
        '(exit ${saveResult.exitCode}):\n$saveOut',
      );
    }

    await runAdb(const <String>[
      'emu',
      'kill',
    ], timeout: const Duration(seconds: 15));
    await emu.exitCode.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        emu.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    emulatorProcess = null;

    await Process.run(
      adbFile.path,
      const <String>['kill-server'],
      environment: env,
      includeParentEnvironment: false,
    );
    runtimeEnv = null;

    final String resolvedWork = workDir.resolveSymbolicLinksSync();
    final String resolvedAvdHome = avdHomeDir.resolveSymbolicLinksSync();
    final String resolvedAvdDir = avdDir.resolveSymbolicLinksSync();

    sanitizeAndRewriteAvdForSave(
      avdDir,
      avdDirPrefixes: <String>[
        avdDir.path,
        resolvedAvdDir,
        '${avdHomeDir.path}/../avd/test.avd',
        '$resolvedAvdHome/../avd/test.avd',
      ],
      avdHomePrefixes: <String>[
        avdHomeDir.path,
        resolvedAvdHome,
        workDir.path,
        resolvedWork,
      ],
      sdkRootPrefixes: <String>[
        resolvedSdkRoot,
        rawSdkRoot,
        Directory(rawSdkRoot).absolute.path,
      ],
    );

    assertNoRemainingHostPaths(
      avdDir,
      forbiddenPrefixes: <String>[
        workDir.path,
        resolvedWork,
        resolvedSdkRoot,
        rawSdkRoot,
      ],
    );

    await copyDirectorySparseWritable(avdDir, Directory(outDirPath));
  } finally {
    for (final sub in signalSubs) {
      await sub.cancel();
    }
    final remainingEmulator = emulatorProcess;
    emulatorProcess = null;
    if (remainingEmulator != null) {
      remainingEmulator.kill(ProcessSignal.sigkill);
      await teardownQuietly(
        () => remainingEmulator.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () => 0,
        ),
      );
    }
    final remainingEnv = runtimeEnv;
    runtimeEnv = null;
    if (remainingEnv != null) {
      await teardownQuietly(() async {
        final Process killProc = await Process.start(
          adbFile.path,
          const <String>['kill-server'],
          environment: remainingEnv,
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
    cleanupQuietly(() {
      if (workDir.existsSync()) {
        workDir.deleteSync(recursive: true);
      }
    });
  }
}

/// Verifies that no `.ini` file inside [avdDir] still contains any host path
/// prefix in [forbiddenPrefixes].
void assertNoRemainingHostPaths(
  Directory avdDir, {
  required List<String> forbiddenPrefixes,
}) {
  for (final FileSystemEntity entity in avdDir.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! File || !entity.path.endsWith('.ini')) continue;
    final String text = entity.readAsStringSync();
    for (final prefix in forbiddenPrefixes) {
      if (prefix.isNotEmpty && text.contains(prefix)) {
        throw StateError(
          'Saved AVD .ini file "${entity.path}" still contains host path '
          '"$prefix".',
        );
      }
    }
  }
}
