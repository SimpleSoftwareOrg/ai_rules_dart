import 'dart:io';

import 'package:flutter_dev/src/android_abi.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp
        .createTempSync('android_abi_test')
        .resolveSymbolicLinksSync()
        .let(Directory.new);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String writeFakeAdb(
    String body, {
    String subPath = 'sdk/platform-tools/adb',
  }) {
    final path = '${tmp.path}/$subPath';
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n$body\n');
    Process.runSync('chmod', <String>['+x', path]);
    return path;
  }

  test('normalizeAndroidAbi accepts known ABIs and trims whitespace', () {
    expect(normalizeAndroidAbi('x86_64\r\n'), 'x86_64');
    expect(normalizeAndroidAbi(' arm64-v8a\n'), 'arm64-v8a');
    expect(normalizeAndroidAbi('armeabi-v7a'), 'armeabi-v7a');
    expect(normalizeAndroidAbi(''), isNull);
    expect(normalizeAndroidAbi('x86'), isNull);
    expect(normalizeAndroidAbi('riscv64'), isNull);
  });

  test('hasAndroidAbisBazelArg detects all repository spellings', () {
    expect(hasAndroidAbisBazelArg(const <String>[]), isFalse);
    expect(hasAndroidAbisBazelArg(const <String>['--config=android']), isFalse);
    expect(
      hasAndroidAbisBazelArg(const <String>[
        '--@rules_flutter//flutter:android_abis=arm64-v8a',
      ]),
      isTrue,
    );
    expect(
      hasAndroidAbisBazelArg(const <String>[
        '--//flutter:android_abis=x86_64',
      ]),
      isTrue,
    );
    expect(
      hasAndroidAbisBazelArg(const <String>[
        '--@@rules_flutter+//flutter:android_abis=',
      ]),
      isTrue,
    );
    expect(
      hasAndroidAbisBazelArg(const <String>[
        '--@rules_flutter//flutter:android_abis',
        'x86_64',
      ]),
      isTrue,
    );
  });

  test('findAdb prefers ANDROID_HOME, then ANDROID_SDK_ROOT, then PATH', () {
    final String homeAdb = writeFakeAdb(
      'exit 0',
      subPath: 'home/platform-tools/adb',
    );
    final String rootAdb = writeFakeAdb(
      'exit 0',
      subPath: 'root/platform-tools/adb',
    );
    final String pathAdb = writeFakeAdb('exit 0', subPath: 'bin/adb');

    expect(
      findAdb(<String, String>{
        'ANDROID_HOME': '${tmp.path}/home',
        'ANDROID_SDK_ROOT': '${tmp.path}/root',
        'PATH': '${tmp.path}/bin',
      }),
      homeAdb,
    );
    expect(
      findAdb(<String, String>{
        'ANDROID_SDK_ROOT': '${tmp.path}/root',
        'PATH': '${tmp.path}/bin',
      }),
      rootAdb,
    );
    expect(findAdb(<String, String>{'PATH': '${tmp.path}/bin'}), pathAdb);
    expect(findAdb(const <String, String>{'PATH': '/nonexistent'}), isNull);
  });

  test(
    'detectAndroidDeviceAbi queries adb with -s and normalizes output',
    () async {
      final log = File('${tmp.path}/adb.log');
      writeFakeAdb('''
echo "\$*" >> ${log.path}
printf 'arm64-v8a\\r\\n'
''');
      final String? abi = await detectAndroidDeviceAbi(
        deviceId: 'R3CR10ABC',
        environment: <String, String>{
          'ANDROID_HOME': '${tmp.path}/sdk',
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        },
      );
      expect(abi, 'arm64-v8a');
      expect(
        log.readAsLinesSync(),
        <String>['-s R3CR10ABC shell getprop ro.product.cpu.abi'],
      );
    },
  );

  test('detectAndroidDeviceAbi omits -s when deviceId is null', () async {
    final log = File('${tmp.path}/adb.log');
    writeFakeAdb('''
echo "\$*" >> ${log.path}
echo x86_64
''');
    final String? abi = await detectAndroidDeviceAbi(
      deviceId: null,
      environment: <String, String>{
        'ANDROID_HOME': '${tmp.path}/sdk',
        'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      },
    );
    expect(abi, 'x86_64');
    expect(log.readAsLinesSync(), <String>['shell getprop ro.product.cpu.abi']);
  });

  test(
    'detectAndroidDeviceAbi skips non-android devices without running adb',
    () async {
      final log = File('${tmp.path}/adb.log');
      writeFakeAdb('echo "\$*" >> ${log.path}; echo x86_64');
      for (final d in <String>[
        'linux',
        'macos',
        'windows',
        'chrome',
        'edge',
        'web-server',
        'all',
      ]) {
        final String? abi = await detectAndroidDeviceAbi(
          deviceId: d,
          environment: <String, String>{
            'ANDROID_HOME': '${tmp.path}/sdk',
            'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          },
        );
        expect(abi, isNull, reason: d);
      }
      expect(log.existsSync(), isFalse);
    },
  );

  test('detectAndroidDeviceAbi returns null on adb failure, unknown ABI, or timeout', () async {
    writeFakeAdb('echo error >&2; exit 1');
    expect(
      await detectAndroidDeviceAbi(
        deviceId: 'emulator-5554',
        environment: <String, String>{
          'ANDROID_HOME': '${tmp.path}/sdk',
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        },
      ),
      isNull,
    );

    writeFakeAdb('echo x86');
    expect(
      await detectAndroidDeviceAbi(
        deviceId: 'emulator-5554',
        environment: <String, String>{
          'ANDROID_HOME': '${tmp.path}/sdk',
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        },
      ),
      isNull,
    );

    writeFakeAdb('sleep 5');
    expect(
      await detectAndroidDeviceAbi(
        deviceId: 'emulator-5554',
        environment: <String, String>{
          'ANDROID_HOME': '${tmp.path}/sdk',
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        },
        timeout: const Duration(milliseconds: 50),
      ),
      isNull,
    );
  });
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
