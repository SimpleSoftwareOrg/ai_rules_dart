import 'dart:convert';
import 'dart:io';

import 'package:flutter_doctor/doctor.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('doctor_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) {
      tmp.deleteSync(recursive: true);
    }
  });

  String join(String a, String b) => '$a${Platform.pathSeparator}$b';

  void writePin(
    String dir, {
    String compileSdk = 'android-36',
    String buildTools = '36.0.0',
    String ndkVersion = '28.2.13676358',
  }) {
    final pin = File(join(dir, 'android_model.json'))
      ..createSync(recursive: true);
    pin.writeAsStringSync(
      jsonEncode(<String, Object?>{
        'schema': 4,
        'projects': <String, Object?>{
          ':app': <String, Object?>{
            'type': 'application',
            'compile_sdk': compileSdk,
            'build_tools': buildTools,
            'ndk_version': ndkVersion,
          },
        },
      }),
    );
  }

  void createAndroidSdk(
    String sdk, {
    bool withPlatform = true,
    bool withBuildTools = true,
    bool withNdk = true,
    String compileSdk = 'android-36',
    String buildTools = '36.0.0',
    String ndkVersion = '28.2.13676358',
  }) {
    Directory(sdk).createSync(recursive: true);
    if (withPlatform) {
      File(join(sdk, 'platforms/$compileSdk/android.jar'))
        ..createSync(recursive: true)
        ..writeAsStringSync('');
    }
    if (withBuildTools) {
      Directory(join(sdk, 'build-tools/$buildTools'))
          .createSync(recursive: true);
    }
    if (withNdk) {
      File(
          join(
            sdk,
            'ndk/$ndkVersion/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('');
    }
  }

  CommandRunner fakeRunner({
    required String bazelStdout,
    int bazelExit = 0,
    int xcodeSelectExit = 0,
    String xcodeSelectStdout = '/Applications/Xcode.app/Contents/Developer\n',
    int xcodebuildExit = 0,
    String xcodebuildStdout = 'Xcode 16.2\nBuild version 16C5032a\n',
  }) =>
      (
        String exe,
        List<String> args, {
        String? workingDirectory,
        Map<String, String>? environment,
      }) async {
        if (exe == 'bazel' || exe.endsWith('/bazel')) {
          return ProcessResult(1, bazelExit, bazelStdout, '');
        }
        if (exe == 'xcode-select') {
          return ProcessResult(2, xcodeSelectExit, xcodeSelectStdout, '');
        }
        if (exe == 'xcodebuild') {
          return ProcessResult(3, xcodebuildExit, xcodebuildStdout, '');
        }
        throw ProcessException(exe, args, 'not found', 2);
      };

  test('fails when Bazel is below version 9', () async {
    final out = StringBuffer();
    final int code = await runDoctor(
      <String>['--workspace=${tmp.path}'],
      environment: const <String, String>{},
      operatingSystem: 'linux',
      dartVersionOverride: '3.13.7',
      sdkMetadata: const DoctorSdkMetadata(
        version: '3.47.9',
        localPath: '',
        isCustom: false,
      ),
      runner: fakeRunner(bazelStdout: 'bazel 8.5.0\n'),
      out: out,
      err: StringBuffer(),
    );

    expect(code, 1);
    expect(out.toString(), contains('Flutter toolchain: 3.47.9 (Dart 3.13.7)'));
    expect(out.toString(), contains('[fail] Bazel: 8.5.0 (below Bazel 9)'));
    expect(out.toString(), contains('Fix: Install Bazel 9 or newer'));
  });

  test('succeeds on Bazel 9+ when no android_model.json exists', () async {
    final out = StringBuffer();
    final int code = await runDoctor(
      <String>['--workspace=${tmp.path}'],
      environment: const <String, String>{},
      operatingSystem: 'linux',
      dartVersionOverride: '3.13.7',
      sdkMetadata: const DoctorSdkMetadata(
        version: '3.47.9',
        localPath: '',
        isCustom: false,
      ),
      runner: fakeRunner(bazelStdout: 'bazel 9.3.0\n'),
      out: out,
      err: StringBuffer(),
    );

    expect(code, 0);
    expect(out.toString(), contains('[ok] Bazel: 9.3.0'));
    expect(
      out.toString(),
      contains('[ok] Android SDK: not required (no android_model.json found)'),
    );
    expect(out.toString(), isNot(contains('ANDROID_HOME is not set')));
    expect(out.toString(), contains('[ok] Apple (Xcode): skipped on linux'));
  });

  test(
    'fails when android_model.json exists and ANDROID_HOME is unset',
    () async {
      writePin(tmp.path);
      final out = StringBuffer();
      final int code = await runDoctor(
        <String>['--workspace=${tmp.path}'],
        environment: const <String, String>{},
        operatingSystem: 'linux',
        dartVersionOverride: '3.13.7',
        sdkMetadata: const DoctorSdkMetadata(
          version: '3.47.9',
          localPath: '',
          isCustom: false,
        ),
        runner: fakeRunner(bazelStdout: 'Build label: 9.3.0\n'),
        out: out,
        err: StringBuffer(),
      );

      expect(code, 1);
      expect(
        out.toString(),
        contains('[fail] Android SDK: ANDROID_HOME is not set'),
      );
      expect(out.toString(), contains('ANDROID_HOME='));
    },
  );

  test('fails with sdkmanager line when Android platform or build-tools are missing', () async {
    writePin(tmp.path);
    final String sdk = join(tmp.path, 'android_sdk');
    createAndroidSdk(
      sdk,
      withPlatform: false,
      withBuildTools: false,
    );

    final out = StringBuffer();
    final int code = await runDoctor(
      <String>['--workspace=${tmp.path}'],
      environment: <String, String>{'ANDROID_HOME': sdk},
      operatingSystem: 'linux',
      dartVersionOverride: '3.13.7',
      sdkMetadata: const DoctorSdkMetadata(
        version: '3.47.9',
        localPath: '',
        isCustom: false,
      ),
      runner: fakeRunner(bazelStdout: 'bazel 9.3.0\n'),
      out: out,
      err: StringBuffer(),
    );

    expect(code, 1);
    expect(out.toString(), contains('platforms;android-36'));
    expect(out.toString(), contains('build-tools;36.0.0'));
    expect(
      out.toString(),
      contains('Fix: sdkmanager "platforms;android-36" "build-tools;36.0.0"'),
    );
  });

  test(
    'passes when android_model.json platform, build-tools, and ndk exist',
    () async {
      writePin(tmp.path);
      final String sdk = join(tmp.path, 'android_sdk');
      createAndroidSdk(sdk);

      final out = StringBuffer();
      final int code = await runDoctor(
        <String>['--workspace=${tmp.path}'],
        environment: <String, String>{'ANDROID_HOME': sdk},
        operatingSystem: 'linux',
        dartVersionOverride: '3.13.7',
        sdkMetadata: const DoctorSdkMetadata(
          version: '3.47.9',
          localPath: '',
          isCustom: false,
        ),
        runner: fakeRunner(bazelStdout: 'bazel 9.3.0\n'),
        out: out,
        err: StringBuffer(),
      );

      expect(code, 0);
      expect(
        out.toString(),
        contains('[ok] Android SDK: $sdk (1 pin satisfied)'),
      );
    },
  );

  test(
    'ignores android_model.json under e2e fixtures at workspace root',
    () async {
      final e2ePinDir = Directory(join(tmp.path, 'e2e/hello_world'))
        ..createSync(recursive: true);
      writePin(e2ePinDir.path);

      final out = StringBuffer();
      final int code = await runDoctor(
        <String>['--workspace=${tmp.path}'],
        environment: const <String, String>{},
        operatingSystem: 'linux',
        dartVersionOverride: '3.13.7',
        sdkMetadata: const DoctorSdkMetadata(
          version: '3.47.9',
          localPath: '',
          isCustom: false,
        ),
        runner: fakeRunner(bazelStdout: 'bazel 9.3.0\n'),
        out: out,
        err: StringBuffer(),
      );

      expect(code, 0);
      expect(
        out.toString(),
        contains(
          '[ok] Android SDK: not required (no android_model.json found)',
        ),
      );
    },
  );

  test('runs Apple Xcode check on macOS and reports ok/fail', () async {
    final okOut = StringBuffer();
    final int okCode = await runDoctor(
      <String>['--workspace=${tmp.path}'],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      dartVersionOverride: '3.13.7',
      sdkMetadata: const DoctorSdkMetadata(
        version: '3.47.9',
        localPath: '',
        isCustom: false,
      ),
      runner: fakeRunner(bazelStdout: 'bazel 9.3.0\n'),
      out: okOut,
      err: StringBuffer(),
    );

    expect(okCode, 0);
    expect(
      okOut.toString(),
      contains(
        '[ok] Apple (Xcode): Xcode 16.2 (/Applications/Xcode.app/Contents/Developer)',
      ),
    );

    final failOut = StringBuffer();
    final int failCode = await runDoctor(
      <String>['--workspace=${tmp.path}'],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      dartVersionOverride: '3.13.7',
      sdkMetadata: const DoctorSdkMetadata(
        version: '3.47.9',
        localPath: '',
        isCustom: false,
      ),
      runner: fakeRunner(
        bazelStdout: 'bazel 9.3.0\n',
        xcodebuildExit: 1,
        xcodebuildStdout: '',
      ),
      out: failOut,
      err: StringBuffer(),
    );

    expect(failCode, 1);
    expect(failOut.toString(), contains('[fail] Apple (Xcode):'));
    expect(failOut.toString(), contains('Fix: Install full Xcode'));
  });

  group('release apps', () {
    String target(String label, {String macro = '', int line = 1}) =>
        jsonEncode(<String, Object?>{
          'type': 'RULE',
          'rule': <String, Object?>{
            'name': label,
            'ruleClass': 'rdf_apk',
            'location': '/ws/BUILD.bazel:$line:20',
            'attribute': <Object?>[
              <String, Object?>{'name': 'tags', 'type': 'STRING_LIST'},
              <String, Object?>{'name': 'generator_name', 'stringValue': macro},
            ],
          },
        });

    Future<DoctorCheckResult> check(
      String targets, {
      int exitCode = 0,
      String mode = 'fastbuild',
      List<List<String>>? calls,
    }) => checkReleaseApps(
      bazelExecutable: 'bazel',
      workspace: tmp.path,
      environment: const <String, String>{},
      os: 'macos',
      runner:
          (
            String exe,
            List<String> args, {
            String? workingDirectory,
            Map<String, String>? environment,
          }) async {
            calls?.add(args);
            return args.first == 'info'
                ? ProcessResult(1, 0, 'COMPILATION_MODE: $mode\n', '')
                : ProcessResult(1, exitCode, targets, '');
          },
    );

    test('names the macro call to tag, and its line', () async {
      final DoctorCheckResult result = await check(
        <String>[
          target('//:shop_release_apk', macro: 'shop_release', line: 55),
          target('//web:shop_web', line: 7),
          target('//it:__login_test_app', macro: 'login_test'),
        ].join('\n'),
      );
      expect(result.status, CheckStatus.warning);
      expect(
        result.summary,
        '`bazel test //...` compiles 2 apps for release:\n'
        '    //:shop_release (BUILD.bazel:55)\n'
        '    //web:shop_web (BUILD.bazel:7)',
      );
      expect(result.fix, contains('`tags = ["manual"],`'));
    });

    test('is ok without such an app', () async {
      final DoctorCheckResult result = await check('');
      expect(result.status, CheckStatus.ok);
      expect(result.summary, '`bazel test //...` compiles no app for release');
    });

    test('is ok when debug is the default mode, and asks no more', () async {
      final calls = <List<String>>[];
      final DoctorCheckResult result = await check(
        target('//:app'),
        mode: 'dbg',
        calls: calls,
      );
      expect(result.status, CheckStatus.ok);
      expect(calls, hasLength(1));
    });

    test('says so when not all packages load', () async {
      expect((await check('', exitCode: 7)).status, CheckStatus.warning);
      final DoctorCheckResult some = await check(target('//:app'), exitCode: 3);
      expect(some.summary, contains('not all packages load'));
      expect(some.summary, contains('//:app'));
    });

    test('leaves out an app limited to another system', () {
      expect(
        releaseAppsQuery('windows'),
        endsWith(
          ' except (attr("target_compatible_with", "//os:", //...)'
          r' except attr("target_compatible_with", "//os:windows\b", //...))',
        ),
      );
      expect(releaseAppsQuery('macos'), contains(r'"//os:(macos|osx)\b"'));
    });

    test('never fetches and never fails the run', () async {
      File(join(tmp.path, 'MODULE.bazel')).writeAsStringSync('');
      final calls = <List<String>>[];
      final out = StringBuffer();
      final int code = await runDoctor(
        <String>['--workspace=${tmp.path}'],
        environment: const <String, String>{},
        operatingSystem: 'linux',
        runner:
            (
              String exe,
              List<String> args, {
              String? workingDirectory,
              Map<String, String>? environment,
            }) async {
              calls.add(args);
              return ProcessResult(
                1,
                0,
                switch (args.first) {
                  '--version' => 'bazel 9.3.0\n',
                  'query' => target('//:app'),
                  _ => 'COMPILATION_MODE: opt\n',
                },
                '',
              );
            },
        out: out,
        err: StringBuffer(),
      );
      expect(code, 0);
      expect(out.toString(), contains('[warning] Release builds: '));
      expect(
        calls.singleWhere((List<String> a) => a.first == 'query'),
        allOf(contains('--nofetch'), contains(releaseAppsQuery('linux'))),
      );
    });
  });
}
