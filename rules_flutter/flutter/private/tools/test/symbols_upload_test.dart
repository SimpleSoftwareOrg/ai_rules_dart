/// Unit tests for `symbols_upload.dart`.
@Tags(['runfiles'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../symbols_upload.dart';

void main() {
  group('parseUploadArgs', () {
    test('parses --dry-run, --config, and --help', () {
      final ParsedUploadArgs dry = parseUploadArgs(<String>['--dry-run']);
      expect(dry.dryRun, isTrue);
      expect(dry.help, isFalse);
      expect(dry.configOverride, isNull);

      final ParsedUploadArgs cfg = parseUploadArgs(<String>[
        '--config',
        'foo/bar.json',
      ]);
      expect(cfg.configOverride, 'foo/bar.json');

      final ParsedUploadArgs cfgEq = parseUploadArgs(<String>[
        '--config=baz.json',
        '--help',
      ]);
      expect(cfgEq.configOverride, 'baz.json');
      expect(cfgEq.help, isTrue);
    });

    test('rejects unknown flags', () {
      expect(
        () => parseUploadArgs(<String>['--bogus']),
        throwsA(
          isA<SymbolsUploadException>().having(
            (e) => e.message,
            'message',
            contains('--dry-run'),
          ),
        ),
      );
    });
  });

  group('buildUploadCommand', () {
    test('builds crashlytics argv with -gsp and -p ios', () {
      const config = UploadConfig(
        targetLabel: '//:upload_symbols',
        appLabel: '//:app_ios',
        service: UploadService.crashlytics,
        compilationMode: 'opt',
        toolPath: '/tools/upload-symbols',
        configPath: '/app/GoogleService-Info.plist',
        dsymPaths: <String>[
          '/dsyms/Runner.app.dSYM',
          '/dsyms/App.framework.dSYM',
        ],
        debugInfoPaths: <String>['/syms/app.ios-arm64.symbols'],
      );
      expect(
        buildUploadCommand(config),
        <String>[
          '/tools/upload-symbols',
          '-gsp',
          '/app/GoogleService-Info.plist',
          '-p',
          'ios',
          '/dsyms/Runner.app.dSYM',
          '/dsyms/App.framework.dSYM',
        ],
      );
    });

    test('builds sentry argv with debug-files upload and all paths', () {
      const config = UploadConfig(
        targetLabel: '//:upload_symbols',
        appLabel: '//:app_ios',
        service: UploadService.sentry,
        compilationMode: 'opt',
        toolPath: '/tools/sentry-cli',
        dsymPaths: <String>['/dsyms/App.framework.dSYM'],
        debugInfoPaths: <String>['/syms/app.ios-arm64.symbols'],
        obfuscationMapPaths: <String>[
          '/syms/app.ios-arm64.obfuscation_map.json',
        ],
      );
      expect(
        buildUploadCommand(config),
        <String>[
          '/tools/sentry-cli',
          'debug-files',
          'upload',
          '/dsyms/App.framework.dSYM',
          '/syms/app.ios-arm64.symbols',
          '/syms/app.ios-arm64.obfuscation_map.json',
        ],
      );
    });

    test('builds custom argv passing all paths directly', () {
      const config = UploadConfig(
        targetLabel: '//:upload_symbols',
        appLabel: '//:app_ios',
        service: UploadService.custom,
        compilationMode: 'opt',
        toolPath: '/tools/custom-upload',
        dsymPaths: <String>['/dsyms/App.framework.dSYM'],
        debugInfoPaths: <String>['/syms/app.ios-arm64.symbols'],
      );
      expect(
        buildUploadCommand(config),
        <String>[
          '/tools/custom-upload',
          '/dsyms/App.framework.dSYM',
          '/syms/app.ios-arm64.symbols',
        ],
      );
    });

    test('fails naming --apple_generate_dsym when dsyms is empty', () {
      const optMissing = UploadConfig(
        targetLabel: '//:upload_symbols',
        appLabel: '//:app_ios',
        service: UploadService.sentry,
        compilationMode: 'opt',
        toolPath: '/tools/sentry-cli',
        dsymPaths: <String>[],
      );
      expect(
        () => buildUploadCommand(optMissing),
        throwsA(
          isA<SymbolsUploadException>().having(
            (e) => e.message,
            'message',
            contains('--apple_generate_dsym'),
          ),
        ),
      );

      const dbgMissing = UploadConfig(
        targetLabel: '//:upload_symbols',
        appLabel: '//:app_ios',
        service: UploadService.sentry,
        compilationMode: 'dbg',
        toolPath: '/tools/sentry-cli',
        dsymPaths: <String>[],
      );
      expect(
        () => buildUploadCommand(dbgMissing),
        throwsA(
          isA<SymbolsUploadException>().having(
            (e) => e.message,
            'message',
            allOf(contains('--apple_generate_dsym'), contains('-c opt')),
          ),
        ),
      );
    });

    test('requires config for crashlytics', () {
      const missingPlist = UploadConfig(
        targetLabel: '//:upload_symbols',
        appLabel: '//:app_ios',
        service: UploadService.crashlytics,
        compilationMode: 'opt',
        toolPath: '/tools/upload-symbols',
        dsymPaths: <String>['/dsyms/App.framework.dSYM'],
      );
      expect(
        () => buildUploadCommand(missingPlist),
        throwsA(
          isA<SymbolsUploadException>().having(
            (e) => e.message,
            'message',
            contains('config'),
          ),
        ),
      );
    });
  });

  group('formatUploadCommand and runUpload', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('symbols_upload_unit_');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('quotes paths with spaces safely for display', () {
      expect(
        formatUploadCommand(<String>[
          '/dir with spaces/upload-symbols',
          '-gsp',
          "/app/My's Info.plist",
        ]),
        r"'/dir with spaces/upload-symbols' -gsp '/app/My'\''s Info.plist'",
      );
    });

    test('--dry-run prints command and paths without invoking tool', () async {
      final tool = File('${tempDir.path}/tool with spaces')
        ..writeAsStringSync('');
      final dsym = Directory('${tempDir.path}/My App.framework.dSYM')
        ..createSync();
      final sym = File('${tempDir.path}/app.ios-arm64.symbols')
        ..writeAsStringSync('');
      final manifest = File('${tempDir.path}/upload.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'target_label': '//:upload_symbols',
            'app_label': '//:app_ios',
            'service': 'sentry',
            'compilation_mode': 'opt',
            'tool': tool.path,
            'config': '',
            'dsyms': <String>[dsym.path],
            'debug_info': <String>[sym.path],
            'obfuscation_map': <String>[],
          }),
        );

      var invoked = false;
      final outBuf = StringBuffer();
      final errBuf = StringBuffer();
      final int rc = await runUpload(
        <String>['--dry-run'],
        env: <String, String>{'FLUTTER_SYMBOLS_UPLOAD_CONFIG': manifest.path},
        out: outBuf,
        err: errBuf,
        executablePath: '${tempDir.path}/upload_symbols',
        processRunner: (List<String> cmd) async {
          invoked = true;
          return 0;
        },
      );

      expect(rc, 0);
      expect(invoked, isFalse);
      expect(errBuf.toString(), isEmpty);
      expect(
        outBuf.toString(),
        allOf(
          contains("'${tool.path}' debug-files upload"),
          contains("'${dsym.path}'"),
          contains(sym.path),
        ),
      );
    });

    test('a refused app is not uploaded, also without dSYMs', () async {
      final manifest = File('${tempDir.path}/upload.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'target_label': '//:upload_symbols',
            'app_label': '//:app_ios',
            'service': 'custom',
            'refusal': '//:app_ios is a debug build',
            'dsyms': <String>[],
          }),
        );
      var invoked = false;
      final err = StringBuffer();
      final int rc = await runUpload(
        const <String>[],
        env: <String, String>{'FLUTTER_SYMBOLS_UPLOAD_CONFIG': manifest.path},
        out: StringBuffer(),
        err: err,
        executablePath: '${tempDir.path}/upload_symbols',
        processRunner: (List<String> cmd) async {
          invoked = true;
          return 0;
        },
      );
      expect(rc, 1);
      expect(invoked, isFalse);
      expect(err.toString(), 'symbols_upload: //:app_ios is a debug build\n');
    });

    test('passes intact argv including spaces to processRunner', () async {
      final tool = File('${tempDir.path}/upload-symbols')
        ..writeAsStringSync('');
      final plist = File('${tempDir.path}/Config With Spaces.plist')
        ..writeAsStringSync('');
      final dsym = Directory('${tempDir.path}/Runner With Space.app.dSYM')
        ..createSync();
      final manifest = File('${tempDir.path}/upload.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'target_label': '//:upload_symbols',
            'app_label': '//:app_ios',
            'service': 'crashlytics',
            'compilation_mode': 'opt',
            'tool': tool.path,
            'config': plist.path,
            'dsyms': <String>[dsym.path],
            'debug_info': <String>[],
            'obfuscation_map': <String>[],
          }),
        );

      List<String>? capturedCmd;
      final int rc = await runUpload(
        const <String>[],
        env: <String, String>{'FLUTTER_SYMBOLS_UPLOAD_CONFIG': manifest.path},
        out: StringBuffer(),
        err: StringBuffer(),
        executablePath: '${tempDir.path}/upload_symbols',
        processRunner: (List<String> cmd) async {
          capturedCmd = cmd;
          return 0;
        },
      );

      expect(rc, 0);
      expect(capturedCmd, <String>[
        tool.path,
        '-gsp',
        plist.path,
        '-p',
        'ios',
        dsym.path,
      ]);
    });

    test('collapses and deduplicates files inside a .dSYM bundle', () async {
      final tool = File('${tempDir.path}/upload-symbols')
        ..writeAsStringSync('');
      final plist = File('${tempDir.path}/GoogleService-Info.plist')
        ..writeAsStringSync('');
      final runnerDsym = Directory('${tempDir.path}/Runner.app.dSYM')
        ..createSync();
      final infoPlist = File('${runnerDsym.path}/Contents/Info.plist')
        ..createSync(recursive: true);
      final dwarf = File('${runnerDsym.path}/Contents/Resources/DWARF/Runner')
        ..createSync(recursive: true);
      final appDsym = Directory('${tempDir.path}/App.framework.dSYM')
        ..createSync();
      final manifest = File('${tempDir.path}/upload.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'target_label': '//:upload_symbols',
            'app_label': '//:app_ios',
            'service': 'crashlytics',
            'compilation_mode': 'opt',
            'tool': tool.path,
            'config': plist.path,
            'dsyms': <String>[infoPlist.path, dwarf.path, appDsym.path],
            'debug_info': <String>[],
            'obfuscation_map': <String>[],
          }),
        );

      List<String>? capturedCmd;
      final int rc = await runUpload(
        const <String>[],
        env: <String, String>{'FLUTTER_SYMBOLS_UPLOAD_CONFIG': manifest.path},
        out: StringBuffer(),
        err: StringBuffer(),
        executablePath: '${tempDir.path}/upload_symbols',
        processRunner: (List<String> cmd) async {
          capturedCmd = cmd;
          return 0;
        },
      );

      expect(rc, 0);
      expect(capturedCmd, <String>[
        tool.path,
        '-gsp',
        plist.path,
        '-p',
        'ios',
        runnerDsym.path,
        appDsym.path,
      ]);
    });

    test('strips .exe when locating sibling fallback manifest', () async {
      final tool = File('${tempDir.path}/custom-upload')..writeAsStringSync('');
      final dsym = Directory('${tempDir.path}/App.framework.dSYM')
        ..createSync();
      File('${tempDir.path}/upload_symbols.symbols_upload.json')
          .writeAsStringSync(
            jsonEncode(<String, Object?>{
              'target_label': '//:upload_symbols',
              'app_label': '//:app_ios',
              'service': 'custom',
              'compilation_mode': 'opt',
              'tool': tool.path,
              'config': '',
              'dsyms': <String>[dsym.path],
              'debug_info': <String>[],
              'obfuscation_map': <String>[],
            }),
          );

      List<String>? capturedCmd;
      final int rc = await runUpload(
        const <String>[],
        env: const <String, String>{},
        out: StringBuffer(),
        err: StringBuffer(),
        executablePath: '${tempDir.path}/upload_symbols.exe',
        processRunner: (List<String> cmd) async {
          capturedCmd = cmd;
          return 0;
        },
      );

      expect(rc, 0);
      expect(capturedCmd, <String>[tool.path, dsym.path]);
    });
  });
}
