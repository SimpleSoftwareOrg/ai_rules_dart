/// Unit and signal-cleanup tests for `android_emulator_snapshot.dart`.
@Tags(['runfiles'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import '../android_emulator_snapshot.dart';

void main() {
  group('parseSnapshotArgs', () {
    test('parses required arguments and defaults --kvm to /dev/kvm', () {
      final ({
        String adbPath,
        String emulatorPath,
        String kvmPath,
        String outDir,
      })
      parsed = parseSnapshotArgs(<String>[
        '--emulator',
        '/rt/sdk/emulator/emulator',
        '--adb',
        '/rt/sdk/platform-tools/adb',
        '--out',
        '/tmp/snapshot_out',
      ]);
      expect(parsed.emulatorPath, '/rt/sdk/emulator/emulator');
      expect(parsed.adbPath, '/rt/sdk/platform-tools/adb');
      expect(parsed.outDir, '/tmp/snapshot_out');
      expect(parsed.kvmPath, '/dev/kvm');
    });

    test('parses explicit --kvm override', () {
      final ({
        String adbPath,
        String emulatorPath,
        String kvmPath,
        String outDir,
      })
      parsed = parseSnapshotArgs(<String>[
        '--emulator',
        '/e',
        '--adb',
        '/a',
        '--out',
        '/o',
        '--kvm',
        '/tmp/fake_kvm',
      ]);
      expect(parsed.kvmPath, '/tmp/fake_kvm');
    });

    test('rejects missing or unexpected arguments', () {
      expect(() => parseSnapshotArgs(<String>[]), throwsArgumentError);
      expect(
        () => parseSnapshotArgs(<String>['--emulator', '/e', '--adb', '/a']),
        throwsArgumentError,
      );
      expect(
        () => parseSnapshotArgs(<String>[
          '--emulator',
          '/e',
          '--adb',
          '/a',
          '--out',
          '/o',
          '--bogus',
        ]),
        throwsArgumentError,
      );
      expect(
        () => parseSnapshotArgs(<String>[
          '--emulator',
          '/e',
          '--adb',
          '/a',
          '--out',
          '/o',
          '--kvm',
          '',
        ]),
        throwsArgumentError,
      );
    });
  });

  group('assertNoRemainingHostPaths', () {
    test('passes when all nested .ini files contain only placeholders', () {
      final Directory tmp = Directory.systemTemp.createTempSync('host_path_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      Directory('${tmp.path}/snapshots/rdf').createSync(recursive: true);
      File('${tmp.path}/hardware-qemu.ini').writeAsStringSync(
        'android.sdk.root = __ANDROID_SDK_ROOT__\n',
      );
      File('${tmp.path}/snapshots/rdf/hardware.ini').writeAsStringSync(
        'android.avd.home = __ANDROID_AVD_HOME__\n',
      );

      assertNoRemainingHostPaths(
        tmp,
        forbiddenPrefixes: const <String>['/tmp/work', '/bazel/sdk'],
      );
    });

    test('throws StateError naming the offending .ini file and host path', () {
      final Directory tmp = Directory.systemTemp.createTempSync('host_path_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      Directory('${tmp.path}/snapshots/rdf').createSync(recursive: true);
      File('${tmp.path}/snapshots/rdf/hardware.ini').writeAsStringSync(
        'kernel.path = /bazel/sdk/system-images/kernel-ranchu\n',
      );

      expect(
        () => assertNoRemainingHostPaths(
          tmp,
          forbiddenPrefixes: const <String>['/bazel/sdk'],
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            allOf(
              contains('snapshots/rdf/hardware.ini'),
              contains('/bazel/sdk'),
            ),
          ),
        ),
      );
    });
  });

  group('SIGTERM cleanup', () {
    test(
      'kills fake emulator, stops adb server, and deletes workDir on SIGTERM',
      () async {
        final runfiles = Runfiles.create();
        final String builderExe = runfiles.rlocation(
          Platform.environment['SNAPSHOT_BUILDER']!,
        );

        final Directory root = Directory.systemTemp.createTempSync(
          'snap_sigterm_',
        );
        addTearDown(() {
          if (root.existsSync()) root.deleteSync(recursive: true);
        });

        final tmpWork = Directory('${root.path}/work_tmp')..createSync();
        final outDir = Directory('${root.path}/out_avd')..createSync();
        final sdkDir = Directory('${root.path}/sdk');
        Directory('${sdkDir.path}/emulator').createSync(recursive: true);
        Directory('${sdkDir.path}/platform-tools').createSync(recursive: true);
        Directory('${root.path}/sysroot').createSync(recursive: true);

        final kvmFile = File('${root.path}/kvm')..writeAsStringSync('');
        final emuFile = File('${sdkDir.path}/emulator/emulator');
        final adbFile = File('${sdkDir.path}/platform-tools/adb');
        final pidFile = File('${root.path}/emu.pid');
        final adbLog = File('${root.path}/adb.log');

        emuFile.writeAsStringSync(
          '#!/bin/sh\n'
          '''
echo \$\$ > "${pidFile.path}"
exec /bin/sleep 300
''',
        );
        adbFile.writeAsStringSync(
          '#!/bin/sh\n'
          '''
echo "\$*" >> "${adbLog.path}"
case "\$*" in
  *getprop*) echo 0 ;;
esac
exit 0
''',
        );
        Process.runSync('/bin/chmod', <String>[
          '755',
          emuFile.path,
          adbFile.path,
        ]);

        final Process proc = await Process.start(
          builderExe,
          <String>[
            '--emulator',
            emuFile.path,
            '--adb',
            adbFile.path,
            '--out',
            outDir.path,
            '--kvm',
            kvmFile.path,
          ],
          environment: <String, String>{'TMPDIR': tmpWork.path},
          includeParentEnvironment: false,
        );
        final Future<String> stderrFuture = proc.stderr
            .transform(utf8.decoder)
            .join();

        var started = false;
        for (var i = 0; i < 100; i++) {
          if (pidFile.existsSync() &&
              pidFile.readAsStringSync().trim().isNotEmpty) {
            started = true;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(
          started,
          isTrue,
          reason:
              'Fake emulator never started; work entries=${tmpWork.listSync()}',
        );

        final int emuPid = int.parse(pidFile.readAsStringSync().trim());
        expect(
          tmpWork.listSync().whereType<Directory>().any(
            (Directory d) => d.path.contains('android_avd_snap_'),
          ),
          isTrue,
        );

        proc.kill();
        final int exitCode = await proc.exitCode.timeout(
          const Duration(seconds: 10),
        );
        final String stderrText = await stderrFuture;
        expect(exitCode, isNot(0), reason: 'stderr: $stderrText');

        var alive = true;
        for (var i = 0; i < 40; i++) {
          final ProcessResult probe = Process.runSync('/bin/kill', <String>[
            '-0',
            '$emuPid',
          ]);
          if (probe.exitCode != 0) {
            alive = false;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(
          alive,
          isFalse,
          reason: 'Fake emulator PID $emuPid survived SIGTERM',
        );
        expect(
          tmpWork.listSync(),
          isEmpty,
          reason: 'Temporary snapshot workDir leaked after SIGTERM',
        );
        expect(adbLog.readAsStringSync(), contains('kill-server'));
      },
    );
  });
}
