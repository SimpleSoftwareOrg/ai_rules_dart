/// Unit tests for `macos_notarize.dart`.
///
/// Tagged `runfiles`: `macos_notarize.dart` imports `package:runfiles`,
/// which Bazel supplies via `@rules_dart//dart/runfiles` on its `dart_test`.
@Tags(['runfiles'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../macos_notarize.dart';
import '../zip_writer.dart';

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

  final machO = Uint8List.fromList([
    ...[0xCF, 0xFA, 0xED, 0xFE],
    ...[0, 0, 0, 0],
  ]);

  File appZip({
    String link = 'MyApp',
    bool nestedExtension = false,
    List<ZipEntry> more = const [],
  }) => File(join(tmp.path, 'MyApp.zip'))
    ..writeAsBytesSync(
      encodeDeterministicZip([
        for (final path in [
          'MacOS/MyApp',
          'Frameworks/libfoo.dylib',
          if (nestedExtension) 'PlugIns/Helper.appex/Contents/MacOS/Helper',
        ])
          ZipEntry(path: 'MyApp.app/Contents/$path', data: machO),
        ZipEntry(
          path: 'MyApp.app/Contents/MacOS/Alias',
          data: utf8.encode(link),
          isSymlink: true,
        ),
        ...more,
      ]),
    );

  /// Makes a bundle at [app], as `ditto` does when it copies one.
  void populateFakeBundle(String app) {
    for (final path in ['MacOS/MyApp', 'Frameworks/libfoo.dylib']) {
      File(join(app, 'Contents/$path'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(machO);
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
  }) =>
      (
        String exe,
        List<String> args, {
        String? workingDirectory,
        Map<String, String>? environment,
      }) async {
        recordedCommands.add('$exe ${args.join(' ')}');
        if (exe == 'ditto') {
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
            populateFakeBundle(args[1]);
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

  test(
    'refuses the app of its rule when the rule says so, not that of --app',
    () async {
      final recorded = <String>[];
      final err = StringBuffer();
      final env = <String, String>{
        'MACOS_NOTARIZE_APP': join(tmp.path, 'none.zip'),
        'MACOS_NOTARIZE_REFUSAL': '//:app is a debug build',
      };
      final int rc = await runMacosNotarize(
        const <String>['--dry-run'],
        environment: env,
        operatingSystem: 'macos',
        runner: stubRunner(recordedCommands: recorded),
        out: StringBuffer(),
        err: err,
      );
      expect(rc, 1);
      expect(err.toString(), 'macos_notarize: //:app is a debug build\n');
      expect(recorded, isEmpty);

      final other = StringBuffer();
      await runMacosNotarize(
        const <String>['--app=other.zip'],
        environment: env,
        operatingSystem: 'macos',
        runner: stubRunner(recordedCommands: recorded),
        out: StringBuffer(),
        err: other,
      );
      expect(
        other.toString(),
        contains('--keychain-profile <name> is required'),
      );
    },
  );

  test('requires --keychain-profile before unpacking or uploading', () async {
    final File zip = appZip();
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
    final File zip = appZip();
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
    expect(
      adhocErr.toString(),
      contains(
        'https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/macos-notarization.md',
      ),
    );
    expect(adhocCalls.where((c) => c.contains('notarytool')), isEmpty);

    // 2. Missing hardened runtime on nested .appex.
    final noRuntimeCalls = <String>[];
    final noRuntimeErr = StringBuffer();
    final int noRuntimeCode = await runMacosNotarize(
      <String>[
        '--keychain-profile=my-profile',
        '--output=$dist',
        '--app=${appZip(nestedExtension: true).path}',
      ],
      environment: const <String, String>{},
      operatingSystem: 'macos',
      runner: stubRunner(
        recordedCommands: noRuntimeCalls,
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
      final File zip = appZip();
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

  test('refuses an archive with a link out of the app unopened', () async {
    final commands = <String>[];
    final err = StringBuffer();
    final int code = await runMacosNotarize(
      ['--app=${appZip(link: '../../../MyApp').path}', '--dry-run'],
      environment: const {},
      operatingSystem: 'macos',
      runner: stubRunner(recordedCommands: commands),
      out: StringBuffer(),
      err: err,
    );
    expect(code, 1);
    expect(
      err.toString(),
      contains('MyApp.zip: ZIP link points outside the app'),
    );
    expect(commands, isEmpty);
  });

  test('takes an archive with attributes of its files', () async {
    final attributes = Uint8List.fromList([0, 5, 0x16, 7, 1]);
    final File zip = appZip(
      more: [
        for (final path in ['._MyApp.app', 'MyApp.app/Contents/MacOS/._MyApp'])
          ZipEntry(path: path, data: attributes),
      ],
    );
    final commands = <String>[];
    final out = StringBuffer();
    final int code = await runMacosNotarize(
      ['--app=${zip.path}', '--dry-run'],
      environment: const {},
      operatingSystem: 'macos',
      runner: stubRunner(recordedCommands: commands),
      out: out,
      err: StringBuffer(),
    );
    expect(code, 0);
    expect(out.toString(), contains('extended attributes left out: 2'));
    expect(commands.where((c) => c.contains('._')), isEmpty);
  });

  test('says in one line which file is not as the archive lists it', () async {
    final File zip = appZip(
      more: [
        ZipEntry(
          path: 'MyApp.app/Contents/a',
          data: utf8.encode('a'),
          crc32Override: 1,
        ),
      ],
    );
    final commands = <String>[];
    final err = StringBuffer();
    final int code = await runMacosNotarize(
      ['--app=${zip.path}', '--dry-run'],
      environment: const {},
      operatingSystem: 'macos',
      runner: stubRunner(recordedCommands: commands),
      out: StringBuffer(),
      err: err,
    );
    expect(code, 1);
    expect(err.toString(), startsWith('macos_notarize: could not unpack '));
    expect(err.toString(), contains('MyApp.app/Contents/a'));
    expect(commands, isEmpty);
  });

  test(
    'happy path submits, staples, validates, and writes .app and .zip',
    () async {
      final File zip = appZip();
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
    final File zip = appZip();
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

  test(
    'rejects Timestamp=none and flags=(adhoc,runtime) in codesign output',
    () {
      expect(
        validateCodesignOutput('''
CodeDirectory v=20500 size=1024 flags=0x10000(runtime)
Timestamp=none
'''),
        contains('timestamp'),
      );
      expect(
        validateCodesignOutput('''
CodeDirectory v=20500 size=1024 flags=0x10000(runtime)
Timestamp=NONE
'''),
        contains('timestamp'),
      );
      expect(
        validateCodesignOutput('''
CodeDirectory v=20500 size=1024 flags=0x10002(adhoc,runtime)
Timestamp=Dec 19, 2026 at 10:00:00 AM
'''),
        contains('ad-hoc'),
      );
    },
  );

  test(
    'handles invalid JSON from notarytool submit without crashing',
    () async {
      final File zip = appZip();
      final recorded = <String>[];
      final err = StringBuffer();

      final int code = await runMacosNotarize(
        <String>[
          '--keychain-profile=my-profile',
          '--output=${join(tmp.path, 'dist')}',
          '--app=${zip.path}',
        ],
        environment: const <String, String>{},
        operatingSystem: 'macos',
        runner: (exe, args, {workingDirectory, environment}) async {
          recorded.add('$exe ${args.join(' ')}');
          if (exe == 'xcrun' &&
              args.length >= 2 &&
              args[0] == 'notarytool' &&
              args[1] == 'submit') {
            return ProcessResult(
              3,
              1,
              'notarytool: network timeout {bad json',
              '',
            );
          }
          return await stubRunner(recordedCommands: <String>[])(
            exe,
            args,
            workingDirectory: workingDirectory,
            environment: environment,
          );
        },
        out: StringBuffer(),
        err: err,
      );

      expect(code, 1);
      expect(recorded.where((c) => c.contains('stapler')), isEmpty);
      expect(err.toString(), contains('status: exit 1'));
      expect(err.toString(), contains('network timeout {bad json'));
    },
  );

  void addExecutableResources(String appDir) {
    for (final rel in <String>[
      'Contents/Resources/asset.json',
      'Contents/Resources/NOTICES',
      'Contents/Resources/font.ttf',
    ]) {
      final f = File(join(appDir, rel))
        ..createSync(recursive: true)
        ..writeAsStringSync('asset-content');
      Process.runSync('chmod', <String>['+x', f.path]);
    }
  }

  test(
    'handles .app/ trailing slash, skips non-Mach-O +x assets, and cleans broken symlink',
    () async {
      final String appDir = join(tmp.path, 'MyApp.app');
      populateFakeBundle(appDir);
      addExecutableResources(appDir);
      expect(
        collectSignedTargets(appDir),
        <String>[
          join(appDir, 'Contents/Frameworks/libfoo.dylib'),
          join(appDir, 'Contents/MacOS/MyApp'),
          appDir,
        ],
      );

      // Pre-create a broken symlink at dist/MyApp.app and pass `--app=.../`.
      final String dist = join(tmp.path, 'dist');
      Directory(dist).createSync(recursive: true);
      Link(join(dist, 'MyApp.app'))
          .createSync(join(tmp.path, 'missing_target'));

      final recorded = <String>[];
      final int code = await runMacosNotarize(
        <String>[
          '--keychain-profile=my-profile',
          '--output=$dist',
          '--app=$appDir/',
        ],
        environment: const <String, String>{},
        operatingSystem: 'macos',
        runner:
            (
              String exe,
              List<String> args, {
              String? workingDirectory,
              Map<String, String>? environment,
            }) async {
              recorded.add('$exe ${args.join(' ')}');
              if (exe == 'ditto' && args.length == 2) {
                populateFakeBundle(args[1]);
                addExecutableResources(args[1]);
                return ProcessResult(1, 0, '', '');
              }
              return await stubRunner(recordedCommands: <String>[])(
                exe,
                args,
                workingDirectory: workingDirectory,
                environment: environment,
              );
            },
        out: StringBuffer(),
        err: StringBuffer(),
      );

      expect(code, 0);
      // Trailing slash stripped from ditto source input.
      expect(
        recorded.any(
          (String c) =>
              c.startsWith('ditto $appDir ') && !c.contains('$appDir/ '),
        ),
        isTrue,
      );
      // Non-Mach-O +x resources were not passed to codesign -dvvv.
      expect(
        recorded.where(
          (String c) =>
              c.contains('codesign') && c.contains('Contents/Resources'),
        ),
        isEmpty,
      );
      // Broken symlink at dist/MyApp.app was replaced by unpacked directory.
      expect(
        FileSystemEntity.typeSync(join(dist, 'MyApp.app'), followLinks: false),
        FileSystemEntityType.directory,
      );
    },
    testOn: '!windows',
  );
}
