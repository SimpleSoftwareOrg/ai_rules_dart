import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../macos_notarize.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('macos_notarize_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) {
      tmp.deleteSync(recursive: true);
    }
  });

  String join(String a, String b) => '$a${Platform.pathSeparator}$b';

  /// Populates an unpacked `.app` bundle inside [destRoot] so fake `ditto`
  /// mirrors macOS bundle layout without needing a host `ditto` binary.
  void populateFakeBundle(
    String destAppDir, {
    bool withNestedExtension = false,
  }) {
    File(join(destAppDir, 'Contents/MacOS/MyApp'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]);
    File(join(destAppDir, 'Contents/Frameworks/libfoo.dylib'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]);
    if (withNestedExtension) {
      File(
          join(
            destAppDir,
            'Contents/PlugIns/Helper.appex/Contents/MacOS/Helper',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]);
    }
  }

  const validCodesignOutput = '''
Executable=/tmp/MyApp.app/Contents/MacOS/MyApp
Identifier=com.example.myapp
Format=app bundle with Mach-O thin (arm64)
CodeDirectory v=20500 size=1024 flags=0x10000(runtime) hashes=24+7 location=embedded
Signature size=9050
Authority=Developer ID Application: Example Corp (TEAM123456)
Authority=Developer ID Certification Authority
Authority=Apple Root CA
Timestamp=Dec 19, 2026 at 10:00:00 AM
Info.plist entries=20
''';

  CommandRunner stubRunner({
    required List<String> recordedCommands,
    Map<String, String> codesignOverrides = const <String, String>{},
    String notaryStatus = 'Accepted',
    String notaryId = 'sub-123',
    String notaryMessage = 'Processing complete',
    String notaryLogStdout = '{"issues":[{"message":"bad binary"}]}',
    bool nestedExtension = false,
  }) =>
      (
        String exe,
        List<String> args, {
        String? workingDirectory,
        Map<String, String>? environment,
      }) async {
        recordedCommands.add('$exe ${args.join(' ')}');
        if (exe == 'ditto') {
          if (args.length >= 4 && args[0] == '-x' && args[1] == '-k') {
            populateFakeBundle(
              join(args[3], 'MyApp.app'),
              withNestedExtension: nestedExtension,
            );
            return ProcessResult(1, 0, '', '');
          }
          if (args.length >= 5 &&
              args[0] == '-c' &&
              args[1] == '-k' &&
              args[2] == '--keepParent') {
            File(args[4])
              ..createSync(recursive: true)
              ..writeAsStringSync('fake-zip');
            return ProcessResult(1, 0, '', '');
          }
          if (args.length == 2) {
            populateFakeBundle(
              args[1],
              withNestedExtension: nestedExtension,
            );
            return ProcessResult(1, 0, '', '');
          }
        }
        if (exe == 'codesign' && args.length == 2 && args[0] == '-dvvv') {
          final String target = args[1];
          for (final MapEntry<String, String> entry
              in codesignOverrides.entries) {
            if (target.endsWith(entry.key)) {
              return ProcessResult(2, 0, '', entry.value);
            }
          }
          return ProcessResult(2, 0, '', validCodesignOutput);
        }
        if (exe == 'xcrun' &&
            args.length >= 2 &&
            args[0] == 'notarytool' &&
            args[1] == 'submit') {
          return ProcessResult(
            3,
            0,
            jsonEncode(<String, Object?>{
              'id': notaryId,
              'status': notaryStatus,
              'message': notaryMessage,
            }),
            '',
          );
        }
        if (exe == 'xcrun' &&
            args.length >= 3 &&
            args[0] == 'notarytool' &&
            args[1] == 'log') {
          return ProcessResult(4, 0, notaryLogStdout, '');
        }
        if (exe == 'xcrun' && args.isNotEmpty && args[0] == 'stapler') {
          return ProcessResult(5, 0, 'The validate action worked!', '');
        }
        return ProcessResult(99, 1, '', 'unexpected command: $exe $args');
      };

  test('requires --keychain-profile before unpacking or uploading', () async {
    final zip = File(join(tmp.path, 'MyApp.zip'))..writeAsStringSync('zip');
    final recorded = <String>[];
    final err = StringBuffer();

    final int code = await runMacosNotarize(
      <String>['--output', join(tmp.path, 'dist'), '--app', zip.path],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      runner: stubRunner(recordedCommands: recorded),
      out: StringBuffer(),
      err: err,
    );

    expect(code, 1);
    expect(err.toString(), contains('--keychain-profile'));
    expect(recorded, isEmpty);
  });

  test('rejects ad-hoc, missing hardened runtime, and missing timestamp on nested code', () async {
    final zip = File(join(tmp.path, 'MyApp.zip'))..writeAsStringSync('zip');
    final String dist = join(tmp.path, 'dist');

    // 1. Ad-hoc signature on nested dylib.
    final adhocCalls = <String>[];
    final adhocErr = StringBuffer();
    final int adhocCode = await runMacosNotarize(
      <String>[
        '--keychain-profile=my-profile',
        '--output=$dist',
        '--app=${zip.path}',
      ],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      runner: stubRunner(
        recordedCommands: adhocCalls,
        codesignOverrides: const <String, String>{
          'libfoo.dylib':
              'Signature=adhoc\nCodeDirectory v=20500 flags=0x10000(runtime)\n',
        },
      ),
      out: StringBuffer(),
      err: adhocErr,
    );
    expect(adhocCode, 1);
    expect(
      adhocErr.toString(),
      contains('MyApp.app/Contents/Frameworks/libfoo.dylib'),
    );
    expect(adhocErr.toString(), contains('adhoc'));
    expect(adhocCalls.where((c) => c.contains('notarytool')), isEmpty);

    // 2. Missing hardened runtime on nested .appex.
    final noRuntimeCalls = <String>[];
    final noRuntimeErr = StringBuffer();
    final int noRuntimeCode = await runMacosNotarize(
      <String>[
        '--keychain-profile=my-profile',
        '--output=$dist',
        '--app=${zip.path}',
      ],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      runner: stubRunner(
        recordedCommands: noRuntimeCalls,
        nestedExtension: true,
        codesignOverrides: const <String, String>{
          'Helper.appex': '''
CodeDirectory v=20400 flags=0x0(none)
Timestamp=Dec 19, 2026 at 10:00:00 AM
''',
        },
      ),
      out: StringBuffer(),
      err: noRuntimeErr,
    );
    expect(noRuntimeCode, 1);
    expect(noRuntimeErr.toString(), contains('Helper.appex'));
    expect(noRuntimeErr.toString(), contains('hardened runtime'));
    expect(noRuntimeCalls.where((c) => c.contains('notarytool')), isEmpty);

    // 3. Missing timestamp on outer app.
    final noTsCalls = <String>[];
    final noTsErr = StringBuffer();
    final int noTsCode = await runMacosNotarize(
      <String>[
        '--keychain-profile=my-profile',
        '--output=$dist',
        '--app=${zip.path}',
      ],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      runner: stubRunner(
        recordedCommands: noTsCalls,
        codesignOverrides: const <String, String>{
          'MyApp.app': '''
CodeDirectory v=20500 flags=0x10000(runtime)
Signed Time=Dec 19, 2026 at 10:00:00 AM
''',
        },
      ),
      out: StringBuffer(),
      err: noTsErr,
    );
    expect(noTsCode, 1);
    expect(noTsErr.toString(), contains('MyApp.app'));
    expect(noTsErr.toString(), contains('timestamp'));
    expect(noTsCalls.where((c) => c.contains('notarytool')), isEmpty);
  });

  test(
    '--dry-run checks codesign and prints exact commands without uploading',
    () async {
      final zip = File(join(tmp.path, 'MyApp.zip'))..writeAsStringSync('zip');
      final recorded = <String>[];
      final out = StringBuffer();

      final int code = await runMacosNotarize(
        <String>[
          '--dry-run',
          '--keychain-profile',
          'ci-notary',
          '--output',
          join(tmp.path, 'dist'),
          '--app',
          zip.path,
        ],
        environment: const <String, String>{},
        operatingSystem: 'macos',
        runner: stubRunner(recordedCommands: recorded),
        out: out,
        err: StringBuffer(),
      );

      expect(code, 0);
      expect(recorded.any((c) => c.startsWith('codesign -dvvv ')), isTrue);
      expect(recorded.where((c) => c.contains('notarytool')), isEmpty);
      expect(recorded.where((c) => c.contains('stapler')), isEmpty);
      expect(out.toString(), contains('ditto -c -k --keepParent'));
      expect(
        out.toString(),
        contains('xcrun notarytool submit'),
      );
      expect(out.toString(), contains('--keychain-profile ci-notary'));
      expect(out.toString(), contains('xcrun stapler staple'));
      expect(out.toString(), contains('xcrun stapler validate'));
    },
  );

  test(
    'happy path submits, staples, validates, and writes .app and .zip',
    () async {
      final zip = File(join(tmp.path, 'MyApp.zip'))..writeAsStringSync('zip');
      final String dist = join(tmp.path, 'dist');
      final recorded = <String>[];
      final out = StringBuffer();

      final int code = await runMacosNotarize(
        <String>[
          '--keychain-profile',
          'my-profile',
          '--output',
          dist,
          '--app',
          zip.path,
        ],
        environment: const <String, String>{},
        operatingSystem: 'macos',
        runner: stubRunner(recordedCommands: recorded),
        out: out,
        err: StringBuffer(),
      );

      expect(code, 0);
      final int submitIdx = recorded.indexWhere(
        (c) => c.contains('notarytool submit'),
      );
      final int stapleIdx = recorded.indexWhere(
        (c) => c.contains('stapler staple'),
      );
      final int validateIdx = recorded.indexWhere(
        (c) => c.contains('stapler validate'),
      );
      expect(submitIdx, greaterThan(0));
      expect(stapleIdx, greaterThan(submitIdx));
      expect(validateIdx, greaterThan(stapleIdx));
      expect(Directory(join(dist, 'MyApp.app')).existsSync(), isTrue);
      expect(File(join(dist, 'MyApp.app.zip')).existsSync(), isTrue);
    },
  );

  test('Invalid submission fetches notarytool log, prints it, exits 1, and skips stapler', () async {
    final zip = File(join(tmp.path, 'MyApp.zip'))..writeAsStringSync('zip');
    final String dist = join(tmp.path, 'dist');
    final recorded = <String>[];
    final err = StringBuffer();

    final int code = await runMacosNotarize(
      <String>[
        '--keychain-profile',
        'my-profile',
        '--output',
        dist,
        '--app',
        zip.path,
      ],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      runner: stubRunner(
        recordedCommands: recorded,
        notaryStatus: 'Invalid',
        notaryId: 'bad-sub-99',
        notaryLogStdout: '{"issues":[{"message":"unsigned nested lib"}]}',
      ),
      out: StringBuffer(),
      err: err,
    );

    expect(code, 1);
    expect(
      recorded.any(
        (c) =>
            c ==
            'xcrun notarytool log bad-sub-99 --keychain-profile my-profile',
      ),
      isTrue,
    );
    expect(recorded.where((c) => c.contains('stapler')), isEmpty);
    expect(err.toString(), contains('status: Invalid'));
    expect(err.toString(), contains('unsigned nested lib'));
  });
}
