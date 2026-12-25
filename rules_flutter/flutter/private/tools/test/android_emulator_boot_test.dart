/// Unit tests for the shared Android emulator AVD snapshot preparation,
/// `.ini` path rewriting, guest clock sync, and cold-boot fallback helper.
library;

import 'dart:io';

import 'package:test/test.dart';

import '../android_emulator_boot.dart';

void main() {
  group('buildAndroidSnapshotAvdConfigContent', () {
    test('disables forceColdBoot while preserving all other AVD settings', () {
      const cold =
          'AvdId=test\n'
          'fastboot.forceColdBoot=yes\n'
          'hw.gpu.mode=swiftshader_indirect\n';
      expect(
        buildAndroidSnapshotAvdConfigContent(cold),
        'AvdId=test\n'
        'fastboot.forceColdBoot=no\n'
        'hw.gpu.mode=swiftshader_indirect\n',
      );
    });
  });

  group('buildAndroidEmulatorBootArguments', () {
    test('cold boot includes -no-snapshot flags and -wipe-data', () {
      final List<String> args = buildAndroidEmulatorBootArguments(
        avdName: 'test',
        consolePort: 5554,
        adbPort: 5555,
      );
      expect(args, contains('-no-snapshot'));
      expect(args, contains('-no-snapshot-save'));
      expect(args, contains('-no-snapshot-load'));
      expect(args, contains('-wipe-data'));
      expect(args, isNot(contains('-snapshot')));
    });

    test('snapshot restore passes -snapshot <name> and -no-snapshot-save', () {
      final List<String> args = buildAndroidEmulatorBootArguments(
        avdName: 'test',
        consolePort: 5554,
        adbPort: 5555,
        snapshotName: androidSnapshotName,
      );
      expect(args, containsAllInOrder(<String>['-snapshot', 'rdf']));
      expect(args, contains('-no-snapshot-save'));
      expect(args, isNot(contains('-no-snapshot')));
      expect(args, isNot(contains('-no-snapshot-load')));
      expect(args, isNot(contains('-wipe-data')));
    });

    test(
      'seed boot omits -no-snapshot and -wipe-data so snapshot can save',
      () {
        final List<String> args = buildAndroidEmulatorBootArguments(
          avdName: 'test',
          consolePort: 5554,
          adbPort: 5555,
          coldBoot: false,
        );
        expect(args, contains('-no-snapshot-load'));
        expect(args, contains('-no-snapshot-save'));
        expect(args, isNot(contains('-no-snapshot')));
        expect(args, isNot(contains('-wipe-data')));
        expect(args, isNot(contains('-snapshot')));
      },
    );
  });

  group('AVD .ini path rewriting', () {
    test('rewrites build paths to placeholders and back to temp run dir', () {
      const buildWork = '/tmp/android_avd_snap_build';
      const buildAvdHome = '$buildWork/.android/avd';
      const buildAvdDir = '$buildAvdHome/test.avd';
      const buildSdkRoot = '/bazel/execroot/external/rt/sdk';

      const originalIni =
          'disk.cachePartition.path = $buildAvdHome/../avd/test.avd/cache.img\n'
          'disk.dataPartition.path = $buildAvdDir/userdata-qemu.img\n'
          'kernel.path = $buildSdkRoot/system-images/android-35/aosp_atd/x86_64//kernel-ranchu\n'
          'android.sdk.root = $buildSdkRoot\n'
          'android.avd.home = $buildAvdHome\n';

      final String saved = rewriteSnapshotIniForSave(
        originalIni,
        avdDirPrefixes: <String>[
          buildAvdDir,
          '$buildAvdHome/../avd/test.avd',
        ],
        avdHomePrefixes: <String>[buildAvdHome, buildWork],
        sdkRootPrefixes: <String>[buildSdkRoot],
      );

      expect(saved, isNot(contains(buildWork)));
      expect(saved, isNot(contains(buildSdkRoot)));
      expect(
        saved,
        contains('disk.cachePartition.path = $avdDirPlaceholder/cache.img'),
      );
      expect(
        saved,
        contains(
          'disk.dataPartition.path = $avdDirPlaceholder/userdata-qemu.img',
        ),
      );
      expect(
        saved,
        contains('kernel.path = $sdkRootPlaceholder/system-images/'),
      );
      expect(saved, contains('android.sdk.root = $sdkRootPlaceholder'));
      expect(saved, contains('android.avd.home = $avdHomePlaceholder'));

      const runAvdHome = '/tmp/test_run/.android/avd';
      const runAvdDir = '$runAvdHome/test.avd';
      const runSdkRoot = '/runfiles/rt/sdk';

      final String restored = rewriteSnapshotIniForRestore(
        saved,
        avdDir: runAvdDir,
        avdHomeDir: runAvdHome,
        sdkRoot: runSdkRoot,
      );

      expect(restored, isNot(contains(avdDirPlaceholder)));
      expect(restored, isNot(contains(avdHomePlaceholder)));
      expect(restored, isNot(contains(sdkRootPlaceholder)));
      expect(
        restored,
        contains('disk.cachePartition.path = $runAvdDir/cache.img'),
      );
      expect(
        restored,
        contains('disk.dataPartition.path = $runAvdDir/userdata-qemu.img'),
      );
      expect(restored, contains('kernel.path = $runSdkRoot/system-images/'));
      expect(restored, contains('android.sdk.root = $runSdkRoot'));
      expect(restored, contains('android.avd.home = $runAvdHome'));
    });

    test(
      'sanitizeAndRewriteAvdForSave removes locks and rewrites nested inis',
      () {
        final Directory tmp = Directory.systemTemp.createTempSync('avd_san_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final avdHome = Directory('${tmp.path}/.android/avd')
          ..createSync(recursive: true);
        final avdDir = Directory('${avdHome.path}/test.avd')
          ..createSync(recursive: true);
        Directory('${avdDir.path}/snapshots/rdf').createSync(recursive: true);
        File('${avdDir.path}/multiinstance.lock').writeAsStringSync('');
        Directory('${avdDir.path}/hardware-qemu.ini.lock').createSync();
        File('${avdDir.path}/hardware-qemu.ini').writeAsStringSync(
          'android.avd.home = ${avdHome.path}\n'
          'disk.dataPartition.path = ${avdDir.path}/userdata-qemu.img\n',
        );
        File('${avdDir.path}/snapshots/rdf/hardware.ini').writeAsStringSync(
          'android.sdk.root = /old/sdk\n',
        );

        sanitizeAndRewriteAvdForSave(
          avdDir,
          avdDirPrefixes: <String>[avdDir.path],
          avdHomePrefixes: <String>[avdHome.path],
          sdkRootPrefixes: const <String>['/old/sdk'],
        );

        expect(File('${avdDir.path}/multiinstance.lock').existsSync(), isFalse);
        expect(
          Directory('${avdDir.path}/hardware-qemu.ini.lock').existsSync(),
          isFalse,
        );
        expect(
          File('${avdDir.path}/hardware-qemu.ini').readAsStringSync(),
          'android.avd.home = $avdHomePlaceholder\n'
          'disk.dataPartition.path = $avdDirPlaceholder/userdata-qemu.img\n',
        );
        expect(
          File('${avdDir.path}/snapshots/rdf/hardware.ini').readAsStringSync(),
          'android.sdk.root = $sdkRootPlaceholder\n',
        );
      },
    );

    test(
      'copyDirectorySparseWritable copies read-only files as writable',
      () async {
        final Directory tmp = Directory.systemTemp.createTempSync('copy_avd_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final src = Directory('${tmp.path}/src/snapshots/rdf')
          ..createSync(recursive: true);
        final roFile = File('${src.path}/ram.bin')..writeAsStringSync('data');
        Process.runSync('/bin/chmod', <String>['0444', roFile.path]);

        final dst = Directory('${tmp.path}/dst');
        await copyDirectorySparseWritable(Directory('${tmp.path}/src'), dst);

        final copied = File('${dst.path}/snapshots/rdf/ram.bin');
        expect(copied.existsSync(), isTrue);
        expect(copied.readAsStringSync(), 'data');
        copied.writeAsStringSync('updated');
        expect(copied.readAsStringSync(), 'updated');
      },
    );
  });

  group('isSnapshotLoadFailureLine', () {
    test(
      'detects emulator snapshot load refusal and cold-boot fallback lines',
      () {
        expect(
          isSnapshotLoadFailureLine(
            "WARNING      | Failed to load snapshot 'rdf'",
          ),
          isTrue,
        );
        expect(
          isSnapshotLoadFailureLine(
            "WARNING      | Device 'cache' does not have the requested snapshot 'rdf'",
          ),
          isTrue,
        );
        expect(
          isSnapshotLoadFailureLine(
            'USER_INFO    | The emulator is performing a cold boot without a saved state',
          ),
          isTrue,
        );
        expect(
          isSnapshotLoadFailureLine(
            'ERROR | Snapshot incompatible with host CPU',
          ),
          isTrue,
        );
        expect(
          isSnapshotLoadFailureLine("INFO         | Loading snapshot 'rdf'..."),
          isFalse,
        );
        expect(
          isSnapshotLoadFailureLine(
            "INFO         | Successfully loaded snapshot 'rdf' using 7144 ms",
          ),
          isFalse,
        );
      },
    );
  });

  group('guest clock sync', () {
    test('formatAndroidDateUtc formats UTC timestamp for toybox date -u', () {
      expect(
        formatAndroidDateUtc(DateTime.utc(2026, 12, 16, 5, 9, 7)),
        '121605092026.07',
      );
    });

    test(
      'syncAndroidGuestClock uses su 0 date -u and falls back to date -u',
      () async {
        final calls = <List<String>>[];
        final bool okFirst = await syncAndroidGuestClock(
          nowUtc: DateTime.utc(2026, 12, 16, 10, 56, 48),
          runAdb:
              (List<String> args, {Duration timeout = Duration.zero}) async {
                calls.add(args);
                return ProcessResult(1, 0, '', '');
              },
        );
        expect(okFirst, isTrue);
        expect(calls, <List<String>>[
          <String>['shell', 'su', '0', 'date', '-u', '121610562026.48'],
        ]);

        final fallbackCalls = <List<String>>[];
        final bool okFallback = await syncAndroidGuestClock(
          nowUtc: DateTime.utc(2026, 12, 16, 10, 56, 48),
          runAdb:
              (List<String> args, {Duration timeout = Duration.zero}) async {
                fallbackCalls.add(args);
                return ProcessResult(1, args.contains('su') ? 1 : 0, '', '');
              },
        );
        expect(okFallback, isTrue);
        expect(fallbackCalls, <List<String>>[
          <String>['shell', 'su', '0', 'date', '-u', '121610562026.48'],
          <String>['shell', 'date', '-u', '121610562026.48'],
        ]);
      },
    );
  });

  group('AndroidEmulatorSession snapshot boot and fallback', () {
    late Directory root;
    late String adbPath;
    late String emuPath;
    late String kvmPath;
    late String tmpDir;
    late Directory snapshotDir;

    void writeScript(String path, String body) {
      File(path).writeAsStringSync('#!/bin/sh\n$body');
      Process.runSync('/bin/chmod', <String>['755', path]);
    }

    setUp(() {
      root = Directory.systemTemp.createTempSync('emu_boot_sess_');
      Directory('${root.path}/sdk/platform-tools').createSync(recursive: true);
      Directory('${root.path}/sdk/emulator').createSync(recursive: true);
      adbPath = '${root.path}/sdk/platform-tools/adb';
      emuPath = '${root.path}/sdk/emulator/emulator';
      kvmPath = '${root.path}/kvm';
      tmpDir = '${root.path}/tmp';
      File(kvmPath).writeAsStringSync('');
      Directory(tmpDir).createSync();

      snapshotDir = Directory('${root.path}/snapshot_avd')
        ..createSync(recursive: true);
      File('${snapshotDir.path}/config.ini').writeAsStringSync(
        'AvdId=test\nfastboot.forceColdBoot=no\n',
      );
      File('${snapshotDir.path}/hardware-qemu.ini').writeAsStringSync(
        'android.avd.home = $avdHomePlaceholder\n'
        'android.sdk.root = $sdkRootPlaceholder\n'
        'disk.dataPartition.path = $avdDirPlaceholder/userdata-qemu.img\n',
      );

      writeScript(adbPath, '''
d="\${0%/*}"
echo "\$*" >> "${root.path}/adb.log"
case "\$*" in
  *getprop*)
    if [ -e "${root.path}/emu_ready" ]; then
      echo 1
    else
      echo 0
    fi ;;
esac
exit 0
''');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    AndroidEmulatorSession makeSession({
      String? snapshot,
      Future<({int adbServerPort, int consolePort, int adbPort})> Function()?
      portAllocator,
    }) => AndroidEmulatorSession(
      emulatorBinary: emuPath,
      adbBinary: adbPath,
      baseTempDir: tmpDir,
      scratchPrefix: 'boot_test',
      kvmPath: kvmPath,
      snapshotDir: snapshot,
      avdIniBuilder: ({
        required String avdDir,
        String avdName = 'test',
        int apiLevel = 35,
      }) => 'path=$avdDir\ntarget=android-$apiLevel\n',
      avdConfigBuilder: ({String avdName = 'test', int apiLevel = 35}) =>
          'AvdId=$avdName\nfastboot.forceColdBoot=yes\n',
      runtimeEnvBuilder:
          ({
            required String sdkRoot,
            required String sysrootDir,
            required String scratchDir,
            required String avdHomeDir,
            required int adbServerPort,
            Object? forwarding,
          }) => <String, String>{
            'PATH': '$sdkRoot/platform-tools:$sdkRoot/emulator',
            'HOME': scratchDir,
            'ANDROID_SDK_ROOT': sdkRoot,
            'ANDROID_AVD_HOME': avdHomeDir,
            'ANDROID_ADB_SERVER_PORT': '$adbServerPort',
          },
      portAllocator:
          portAllocator ??
          () async => (adbServerPort: 45500, consolePort: 5554, adbPort: 5555),
    );

    test(
      'boots from snapshot copy, rewrites ini, and syncs guest clock',
      () async {
        writeScript(emuPath, '''
echo "\$*" >> "${root.path}/emu.log"
/bin/cp "\$ANDROID_AVD_HOME/test.avd/hardware-qemu.ini" "${root.path}/seen_hw.ini"
echo "INFO | Loading snapshot 'rdf'..."
echo "INFO | Successfully loaded snapshot 'rdf' using 100 ms"
: > "${root.path}/emu_ready"
exec /bin/sleep 30
''');

        final AndroidEmulatorSession session = makeSession(
          snapshot: snapshotDir.path,
        );
        await session.prepare(verifyKvm: (_) {});
        await session.startAdbServer();
        await session.boot(bootTimeout: const Duration(seconds: 10));
        addTearDown(session.dispose);

        expect(session.bootedFromSnapshot, isTrue);
        expect(session.fellBackToColdBoot, isFalse);

        final String emuArgs = File('${root.path}/emu.log').readAsStringSync();
        expect(emuArgs, contains('-snapshot rdf'));
        expect(emuArgs, contains('-no-snapshot-save'));
        expect(emuArgs, isNot(contains('-wipe-data')));

        final String seenHw = File('${root.path}/seen_hw.ini')
            .readAsStringSync();
        expect(seenHw, isNot(contains(avdHomePlaceholder)));
        expect(seenHw, isNot(contains(sdkRootPlaceholder)));
        expect(seenHw, isNot(contains(avdDirPlaceholder)));
        expect(seenHw, contains('android.sdk.root = ${root.path}/sdk'));
        expect(
          seenHw,
          contains('${session.scratchDir!.path}/.android/avd/test.avd'),
        );

        final String adbLog = File('${root.path}/adb.log').readAsStringSync();
        expect(adbLog, contains('shell su 0 date -u'));
      },
    );

    test(
      'falls back to cold boot with -wipe-data when snapshot load fails',
      () async {
        writeScript(emuPath, '''
echo "\$*" >> "${root.path}/emu.log"
case "\$*" in
  *"-snapshot rdf"*)
    echo "WARNING      | Failed to load snapshot 'rdf'"
    echo "USER_INFO    | The emulator is performing a cold boot"
    exec /bin/sleep 30
    ;;
  *)
    /bin/cp "\$ANDROID_AVD_HOME/test.avd/config.ini" "${root.path}/cold_config.ini"
    : > "${root.path}/emu_ready"
    exec /bin/sleep 30
    ;;
esac
''');

        final AndroidEmulatorSession session = makeSession(
          snapshot: snapshotDir.path,
        );
        await session.prepare(verifyKvm: (_) {});
        await session.startAdbServer();
        await session.boot(bootTimeout: const Duration(seconds: 15));
        addTearDown(session.dispose);

        expect(session.bootedFromSnapshot, isFalse);
        expect(session.fellBackToColdBoot, isTrue);

        final List<String> invocations = File('${root.path}/emu.log')
            .readAsLinesSync();
        expect(invocations, hasLength(2));
        expect(invocations[0], contains('-snapshot rdf'));
        expect(invocations[1], contains('-no-snapshot'));
        expect(invocations[1], contains('-wipe-data'));

        expect(
          File('${root.path}/cold_config.ini').readAsStringSync(),
          contains('fastboot.forceColdBoot=yes'),
        );
      },
    );

    test(
      'falls back to cold boot when snapshot attempt exits prematurely',
      () async {
        writeScript(emuPath, '''
echo "\$*" >> "${root.path}/emu.log"
case "\$*" in
  *"-snapshot rdf"*)
    echo "ERROR | CPU mismatch"
    exit 1
    ;;
  *)
    : > "${root.path}/emu_ready"
    exec /bin/sleep 30
    ;;
esac
''');

        final AndroidEmulatorSession session = makeSession(
          snapshot: snapshotDir.path,
        );
        await session.prepare(verifyKvm: (_) {});
        await session.startAdbServer();
        await session.boot(bootTimeout: const Duration(seconds: 15));
        addTearDown(session.dispose);

        expect(session.bootedFromSnapshot, isFalse);
        expect(session.fellBackToColdBoot, isTrue);
        expect(File('${root.path}/emu.log').readAsLinesSync(), hasLength(2));
      },
    );

    test('falls back to cold boot when snapshot attempt times out', () async {
      writeScript(adbPath, '''
echo "\$*" >> "${root.path}/adb.log"
case "\$*" in
  *getprop*)
    if [ -e "${root.path}/emu_cold_started" ]; then
      echo 1
    else
      echo 0
    fi ;;
esac
exit 0
''');
      writeScript(emuPath, '''
echo "\$*" >> "${root.path}/emu.log"
case "\$*" in
  *"-snapshot rdf"*)
    exec /bin/sleep 30
    ;;
  *)
    : > "${root.path}/emu_cold_started"
    exec /bin/sleep 30
    ;;
esac
''');

      final AndroidEmulatorSession session = makeSession(
        snapshot: snapshotDir.path,
      );
      await session.prepare(verifyKvm: (_) {});
      await session.startAdbServer();
      await session.boot(
        bootTimeout: const Duration(seconds: 15),
        snapshotBootTimeout: const Duration(milliseconds: 500),
      );
      addTearDown(session.dispose);

      expect(session.bootedFromSnapshot, isFalse);
      expect(session.fellBackToColdBoot, isTrue);
      final List<String> invocations = File('${root.path}/emu.log')
          .readAsLinesSync();
      expect(invocations, hasLength(2));
      expect(invocations[0], contains('-snapshot rdf'));
      expect(invocations[1], contains('-wipe-data'));
    });

    test(
      'dispose during snapshot boot skips cold-boot fallback and keeps scratch deleted',
      () async {
        final startedMarker = File('${root.path}/emu_started');
        writeScript(emuPath, '''
echo "\$*" >> "${root.path}/emu.log"
: > "${startedMarker.path}"
exec /bin/sleep 30
''');

        final AndroidEmulatorSession session = makeSession(
          snapshot: snapshotDir.path,
        );
        await session.prepare(verifyKvm: (_) {});
        await session.startAdbServer();
        final Directory scratchDir = session.scratchDir!;
        expect(scratchDir.existsSync(), isTrue);

        final Future<Duration> bootFuture = session.boot(
          bootTimeout: const Duration(seconds: 10),
          snapshotBootTimeout: const Duration(seconds: 10),
        );

        final waitWatch = Stopwatch()..start();
        while (!startedMarker.existsSync() &&
            waitWatch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(startedMarker.existsSync(), isTrue);

        await session.dispose();
        await bootFuture;

        expect(session.fellBackToColdBoot, isFalse);
        expect(scratchDir.existsSync(), isFalse);
        final List<String> invocations = File('${root.path}/emu.log')
            .readAsLinesSync();
        expect(invocations, hasLength(1));
        expect(invocations[0], contains('-snapshot rdf'));
      },
    );

    test(
      'dispose while wait-for-device is in flight aborts cleanly without getprop StateError',
      () async {
        final waitStarted = File('${root.path}/wait_started');
        writeScript(emuPath, '''
echo "\$*" >> "${root.path}/emu.log"
exec /bin/sleep 30
''');
        writeScript(adbPath, '''
echo "\$*" >> "${root.path}/adb.log"
case "\$*" in
  *wait-for-device*)
    : > "${waitStarted.path}"
    /bin/sleep 0.25
    exit 0 ;;
esac
exit 0
''');

        final AndroidEmulatorSession session = makeSession(
          snapshot: snapshotDir.path,
        );
        await session.prepare(verifyKvm: (_) {});
        await session.startAdbServer();
        final Directory scratchDir = session.scratchDir!;

        final Future<Duration> bootFuture = session.boot(
          bootTimeout: const Duration(seconds: 10),
          snapshotBootTimeout: const Duration(seconds: 10),
        );

        final watch = Stopwatch()..start();
        while (!waitStarted.existsSync() &&
            watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(waitStarted.existsSync(), isTrue);

        await session.dispose();
        await bootFuture;

        expect(session.fellBackToColdBoot, isFalse);
        expect(scratchDir.existsSync(), isFalse);
        final List<String> adbLines = File('${root.path}/adb.log')
            .readAsLinesSync();
        expect(adbLines.where((l) => l.contains('getprop')), isEmpty);
      },
    );

    test(
      'dispose during syncAndroidGuestClock skips direct date fallback without throwing',
      () async {
        final suStarted = File('${root.path}/su_started');
        writeScript(emuPath, '''
echo "\$*" >> "${root.path}/emu.log"
exec /bin/sleep 30
''');
        writeScript(adbPath, '''
echo "\$*" >> "${root.path}/adb.log"
case "\$*" in
  *getprop*)
    echo 1
    exit 0 ;;
  *"su 0 date"*)
    : > "${suStarted.path}"
    /bin/sleep 0.25
    exit 1 ;;
esac
exit 0
''');

        final AndroidEmulatorSession session = makeSession(
          snapshot: snapshotDir.path,
        );
        await session.prepare(verifyKvm: (_) {});
        await session.startAdbServer();
        final Directory scratchDir = session.scratchDir!;

        final Future<Duration> bootFuture = session.boot(
          bootTimeout: const Duration(seconds: 10),
          snapshotBootTimeout: const Duration(seconds: 10),
        );

        final watch = Stopwatch()..start();
        while (!suStarted.existsSync() &&
            watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(suStarted.existsSync(), isTrue);

        await session.dispose();
        await bootFuture;

        expect(scratchDir.existsSync(), isFalse);
        final List<String> adbLines = File('${root.path}/adb.log')
            .readAsLinesSync();
        expect(
          adbLines.where((l) => l.contains('shell date -u')),
          isEmpty,
        );
      },
    );

    test('bootLogBlock preserves repeated lines in the tail by line index', () {
      final AndroidEmulatorSession session = makeSession();
      for (var i = 0; i < 160; i++) {
        session.recordEmulatorLogLine(
          'emu-out',
          i == 159 ? 'repeated line' : (i == 0 ? 'repeated line' : 'line $i'),
        );
      }
      final String block = session.bootLogBlock();
      expect(block, contains('[... last lines ...]'));
      expect(
        '[emu-out] repeated line'.allMatches(block),
        hasLength(2),
      );
    });

    Future<int> freePort() async {
      final ServerSocket socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int port = socket.port;
      await socket.close();
      return port;
    }

    test(
      'startAdbServer retries on protocol fault and updates ports, serial, '
      'and env',
      () async {
        final int p1 = await freePort();
        final int p2 = await freePort();
        final candidates =
            <({int adbServerPort, int consolePort, int adbPort})>[
              (adbServerPort: p1, consolePort: 5554, adbPort: 5555),
              (adbServerPort: p2, consolePort: 5556, adbPort: 5557),
            ];
        var allocCalls = 0;
        writeScript(adbPath, '''
echo "\$ANDROID_ADB_SERVER_PORT \$*" >> "${root.path}/adb.log"
if [ "\$ANDROID_ADB_SERVER_PORT" = "$p1" ]; then
  echo "error: protocol fault (status 00 00 12 04?!)" >&2
  exit 1
fi
case "\$*" in
  *getprop*)
    echo 1
    exit 0 ;;
esac
exit 0
''');
        writeScript(emuPath, '''
echo "\$ANDROID_ADB_SERVER_PORT \$*" >> "${root.path}/emu.log"
exec /bin/sleep 30
''');

        final AndroidEmulatorSession session = makeSession(
          portAllocator: () async => candidates[allocCalls++],
        );
        await session.prepare(verifyKvm: (_) {});
        await session.startAdbServer();
        await session.boot(bootTimeout: const Duration(seconds: 10));
        addTearDown(session.dispose);

        expect(allocCalls, 2);
        expect(session.ports, candidates[1]);
        expect(session.serial, 'emulator-5556');
        expect(session.runtimeEnv['ANDROID_ADB_SERVER_PORT'], '$p2');
        final List<String> adbLines = File('${root.path}/adb.log')
            .readAsLinesSync();
        expect(adbLines.take(2), <String>[
          '$p1 start-server',
          '$p2 start-server',
        ]);
        final String emuLine = File('${root.path}/emu.log').readAsStringSync();
        expect(emuLine, contains('$p2 '));
        expect(emuLine, contains('-ports 5556,5557'));
      },
    );

    test(
      'startAdbServer fails after three port conflicts and names all tried '
      'ports',
      () async {
        final int p1 = await freePort();
        final int p2 = await freePort();
        final int p3 = await freePort();
        final candidates =
            <({int adbServerPort, int consolePort, int adbPort})>[
              (adbServerPort: p1, consolePort: 5554, adbPort: 5555),
              (adbServerPort: p2, consolePort: 5556, adbPort: 5557),
              (adbServerPort: p3, consolePort: 5558, adbPort: 5559),
            ];
        var allocCalls = 0;
        writeScript(emuPath, 'exit 0\n');
        writeScript(adbPath, '''
echo "\$ANDROID_ADB_SERVER_PORT \$*" >> "${root.path}/adb.log"
case "\$ANDROID_ADB_SERVER_PORT" in
  "$p2") echo "Address already in use" >&2 ;;
  *) echo "error: protocol fault (status 00 00 12 04?!)" >&2 ;;
esac
exit 1
''');

        final AndroidEmulatorSession session = makeSession(
          portAllocator: () async => candidates[allocCalls++],
        );
        await session.prepare(verifyKvm: (_) {});
        addTearDown(() => session.dispose(killAdbServer: false));

        await expectLater(
          session.startAdbServer(),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              allOf(
                contains('3 attempts'),
                contains('$p1'),
                contains('$p2'),
                contains('$p3'),
              ),
            ),
          ),
        );
        expect(allocCalls, 3);
        expect(File('${root.path}/adb.log').readAsLinesSync(), <String>[
          '$p1 start-server',
          '$p2 start-server',
          '$p3 start-server',
        ]);
      },
    );

    test('startAdbServer fails immediately on unrelated adb error', () async {
      final int p1 = await freePort();
      final int p2 = await freePort();
      final candidates = <({int adbServerPort, int consolePort, int adbPort})>[
        (adbServerPort: p1, consolePort: 5554, adbPort: 5555),
        (adbServerPort: p2, consolePort: 5556, adbPort: 5557),
      ];
      var allocCalls = 0;
      writeScript(emuPath, 'exit 0\n');
      writeScript(adbPath, '''
echo "\$ANDROID_ADB_SERVER_PORT \$*" >> "${root.path}/adb.log"
echo "error: unknown flag --bogus" >&2
exit 1
''');

      final AndroidEmulatorSession session = makeSession(
        portAllocator: () async => candidates[allocCalls++],
      );
      await session.prepare(verifyKvm: (_) {});
      addTearDown(() => session.dispose(killAdbServer: false));

      await expectLater(
        session.startAdbServer(),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            allOf(
              contains('Failed to start hermetic adb server on port $p1:\n'),
              contains('error: unknown flag --bogus'),
            ),
          ),
        ),
      );
      expect(allocCalls, 1);
      expect(File('${root.path}/adb.log').readAsLinesSync(), <String>[
        '$p1 start-server',
      ]);
    });

    test(
      'startAdbServer retries when a non-adb listener holds the port',
      () async {
        final ServerSocket occupied = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(occupied.close);
        final int p1 = occupied.port;
        final int p2 = await freePort();
        final candidates =
            <({int adbServerPort, int consolePort, int adbPort})>[
              (adbServerPort: p1, consolePort: 5554, adbPort: 5555),
              (adbServerPort: p2, consolePort: 5556, adbPort: 5557),
            ];
        var allocCalls = 0;
        writeScript(emuPath, 'exit 0\n');
        writeScript(adbPath, '''
echo "\$ANDROID_ADB_SERVER_PORT \$*" >> "${root.path}/adb.log"
if [ "\$ANDROID_ADB_SERVER_PORT" = "$p1" ]; then
  echo "error: unexpected server response" >&2
  exit 1
fi
exit 0
''');

        final AndroidEmulatorSession session = makeSession(
          portAllocator: () async => candidates[allocCalls++],
        );
        await session.prepare(verifyKvm: (_) {});
        addTearDown(session.dispose);
        await session.startAdbServer();

        expect(allocCalls, 2);
        expect(session.ports, candidates[1]);
        expect(session.serial, 'emulator-5556');
        expect(session.runtimeEnv['ANDROID_ADB_SERVER_PORT'], '$p2');
        expect(File('${root.path}/adb.log').readAsLinesSync(), <String>[
          '$p1 start-server',
          '$p2 start-server',
        ]);
      },
    );
  });
}
