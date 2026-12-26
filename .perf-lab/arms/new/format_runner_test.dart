import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pub_semver/pub_semver.dart';
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'format_options.dart' show extractFormatOptionsBytes;
import 'format_runner.dart'
    show FormatCleanCache, FormatMode, resolveFormatMode, runFormatRequest;

/// The `dart` of every SDK the rules list, one each.
late List<String> _sdkDartPaths;

/// The `dart` of the rules' default SDK: the one `format_runner` is built with
/// and so the only one that loads its kernel. Empty on direct runs.
late String _defaultDartPath;

/// The `format_runner` kernel binary under test (first test arg). Empty on
/// direct `dart path/to/format_runner_test.dart` runs, where the binary is
/// unavailable; the worker subprocess test below skips itself in that case.
late String _toolDillPath;
late Directory _tmp;

/// The version an SDK's `version` file states, for the SDK whose `dart` is [dartBin].
String _sdkVersionOf(String dartBin) =>
    File('${File(dartBin).parent.parent.path}/version')
        .readAsStringSync()
        .trim();

String _defaultAotRuntime() =>
    '${File(_defaultDartPath).parent.path}/dartaotruntime'
    '${Platform.isWindows ? '.exe' : ''}';

void main(List<String> args) {
  final r = Runfiles.create();
  if (args.length >= 3) {
    // Under Bazel: the tool, the default SDK, then every listed SDK (the
    // default among them, so it is dropped from the list once).
    _toolDillPath = r.rlocation(args[0]);
    _defaultDartPath = r.rlocation(args[1]);
    _sdkDartPaths = {for (final a in args.sublist(2)) r.rlocation(a)}.toList();
  } else {
    _toolDillPath = '';
    _defaultDartPath = '';
    _sdkDartPaths = [for (final a in args) r.rlocation(a)];
  }

  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('format_runner_test.');
  });

  tearDown(() {
    _tmp.deleteSync(recursive: true);
  });

  test(
    'resolveFormatMode matches Starlark gate across SDKs and language versions',
    () {
      final FormatMode mLatest3141 = resolveFormatMode('3.14.1', 'latest');
      expect(mLatest3141.inProcess, isTrue);
      expect(mLatest3141.languageVersion, '3.14');
      expect(mLatest3141.parsedLanguageVersion, Version(3, 14, 0));
      expect(mLatest3141.sdkLanguageVersion, Version(3, 14, 0));

      final FormatMode mEmpty3140 = resolveFormatMode('3.14.0', '');
      expect(mEmpty3140.inProcess, isTrue);
      expect(mEmpty3140.languageVersion, '3.14');
      expect(mEmpty3140.parsedLanguageVersion, Version(3, 14, 0));

      final FormatMode mShort = resolveFormatMode('3.14.1', '3.6');
      expect(mShort.inProcess, isTrue);
      expect(mShort.languageVersion, '3.6');
      expect(mShort.parsedLanguageVersion, Version(3, 6, 0));

      final FormatMode mMin = resolveFormatMode('3.14.0', '2.12');
      expect(mMin.inProcess, isTrue);
      expect(mMin.languageVersion, '2.12');

      final FormatMode mMax2x = resolveFormatMode('3.14.1', '2.19');
      expect(mMax2x.inProcess, isTrue);
      expect(mMax2x.languageVersion, '2.19');

      // Out-of-range or non-existent language versions fall back to CLI.
      final FormatMode mInvalid2x = resolveFormatMode('3.14.1', '2.20');
      expect(mInvalid2x.inProcess, isFalse);
      expect(mInvalid2x.languageVersion, '2.20');
      expect(mInvalid2x.parsedLanguageVersion, isNull);

      final FormatMode mPreNullSafety = resolveFormatMode('3.14.1', '2.11');
      expect(mPreNullSafety.inProcess, isFalse);
      expect(mPreNullSafety.languageVersion, '2.11');

      final FormatMode mFutureLv = resolveFormatMode('3.14.1', '3.15');
      expect(mFutureLv.inProcess, isFalse);
      expect(mFutureLv.languageVersion, '3.15');

      // Other SDK versions fall back to the SDK's own dart format CLI and map
      // `latest` to the SDK's `<major>.<minor>`, never 3.15.
      final FormatMode mPrevious = resolveFormatMode('3.13.5', 'latest');
      expect(mPrevious.inProcess, isFalse);
      expect(mPrevious.languageVersion, '3.13');

      final FormatMode mSdk311 = resolveFormatMode('3.11.0', 'latest');
      expect(mSdk311.inProcess, isFalse);
      expect(mSdk311.languageVersion, '3.11');

      final FormatMode mSdk315 = resolveFormatMode(
        '3.15.0-100.0.dev',
        'latest',
      );
      expect(mSdk315.inProcess, isFalse);
      expect(mSdk315.languageVersion, '3.15');
    },
  );

  test('format_runner agrees with SDK dart format on accepted and rewritten files across every listed SDK', () async {
    expect(_sdkDartPaths, isNotEmpty);
    final seenSdkVersions = <String>{};

    for (final String dartBin in _sdkDartPaths) {
      final String sdkRoot = File(dartBin).parent.parent.path;
      final String sdkVersion = File('$sdkRoot/version')
          .readAsStringSync()
          .trim();
      seenSdkVersions.add(sdkVersion);

      // The next language version after the SDK's own: a file that asks for it
      // is above the SDK whichever SDK it is.
      final sdk = Version.parse(sdkVersion);
      final aboveSdk = '${sdk.major}.${sdk.minor + 1}';
      final cases =
          <
            ({
              String name,
              String languageVersion,
              String? optionsYaml,
              String content,
              bool expectPass,
            })
          >[
            (
              name: 'tall_accepted',
              languageVersion: 'latest',
              optionsYaml: null,
              content: "void main() {\n  print('hello');\n}\n",
              expectPass: true,
            ),
            (
              name: 'tall_rewritten',
              languageVersion: 'latest',
              optionsYaml: null,
              content: "void main() {   print('hello'); }\n",
              expectPass: false,
            ),
            (
              name: 'short_3_6_accepted',
              languageVersion: '3.6',
              optionsYaml: null,
              content:
                  'int sum(\n'
                  '  int firstOperandWithALongName,\n'
                  '  int secondOperandWithALongName,\n'
                  ') =>\n'
                  '    firstOperandWithALongName + secondOperandWithALongName;\n',
              expectPass: true,
            ),
            (
              name: 'short_3_6_rewritten',
              languageVersion: '3.6',
              optionsYaml: null,
              content:
                  'int sum(\n'
                  '  int firstOperandWithALongName,\n'
                  '  int secondOperandWithALongName,\n'
                  ') => firstOperandWithALongName +\n'
                  '    secondOperandWithALongName;\n',
              expectPass: false,
            ),
            (
              name: 'preserve_trailing_commas_accepted',
              languageVersion: 'latest',
              optionsYaml: 'formatter:\n  trailing_commas: preserve\n',
              content: 'void f(\n  int a,\n) {}\n',
              expectPass: true,
            ),
            (
              name: 'automate_trailing_commas_rewritten',
              languageVersion: 'latest',
              optionsYaml: null,
              content: 'void f(\n  int a,\n) {}\n',
              expectPass: false,
            ),
            (
              name: 'override_above_sdk_rejected',
              languageVersion: '3.6',
              optionsYaml: null,
              content:
                  '// @dart=$aboveSdk\nclass Point(final int x, final int y);\n',
              expectPass: false,
            ),
            (
              name: 'cli_fallback_accepted',
              languageVersion: '2.12',
              optionsYaml: null,
              content: 'void main() {}\n',
              expectPass: true,
            ),
            (
              name: 'cli_fallback_rewritten',
              languageVersion: '2.12',
              optionsYaml: null,
              content: 'void main() {  }\n',
              expectPass: false,
            ),
          ];

      for (final c in cases) {
        final caseDir = Directory('${_tmp.path}/${sdkVersion}_${c.name}')
          ..createSync(recursive: true);
        final projDir = Directory('${caseDir.path}/proj');
        Directory('${projDir.path}/src/pkg/lib').createSync(recursive: true);
        Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
        File('${projDir.path}/.dart_tool/package_config.json')
            .writeAsStringSync(
              jsonEncode({'configVersion': 2, 'packages': <Object?>[]}),
            );
        final relFiles = <String>['pkg/lib/a.dart'];
        if (c.optionsYaml != null) {
          File('${projDir.path}/src/pkg/analysis_options.yaml')
              .writeAsStringSync(c.optionsYaml!);
          relFiles.add('pkg/analysis_options.yaml');
        }
        final srcFile = File('${projDir.path}/src/pkg/lib/a.dart')
          ..writeAsStringSync(c.content);
        File('${projDir.path}/.dart_tool/src_manifest.txt')
            .writeAsStringSync('${relFiles.join('\n')}\n');

        // 1. Run the SDK's own `dart format` CLI directly to verify ground truth.
        final String resolvedLv = resolveFormatMode(
          sdkVersion,
          c.languageVersion,
        ).languageVersion;
        final ProcessResult sdkRes = Process.runSync(
          dartBin,
          [
            'format',
            '--output=none',
            '--set-exit-if-changed',
            '--language-version=$resolvedLv',
            srcFile.path,
          ],
          environment: dartBin.endsWith('.exe')
              ? {'USERPROFILE': caseDir.path, 'LOCALAPPDATA': caseDir.path}
              : {'HOME': caseDir.path},
        );
        expect(
          sdkRes.exitCode == 0,
          c.expectPass,
          reason:
              'SDK $sdkVersion dart format on ${c.name}: '
              'exit=${sdkRes.exitCode}\n${sdkRes.stdout}\n${sdkRes.stderr}',
        );

        // 2. Run format_runner in its normal mode for this SDK and languageVersion.
        final manifest = File('${caseDir.path}/manifest.txt')
          ..writeAsStringSync('src/pkg/lib/a.dart\n');
        final stamp = File('${caseDir.path}/stamp');
        final outBuf = StringBuffer();
        final errBuf = StringBuffer();
        final int runnerExit = await runFormatRequest(
          [
            '--dart',
            dartBin,
            '--sdk-version',
            sdkVersion,
            '--project',
            projDir.path,
            '--manifest',
            manifest.path,
            '--stamp',
            stamp.path,
            '--language-version',
            c.languageVersion,
          ],
          outSink: outBuf,
          errSink: errBuf,
        );
        expect(
          runnerExit == 0,
          c.expectPass,
          reason:
              'format_runner on SDK $sdkVersion (${c.name}): '
              'exit=$runnerExit\n$outBuf\n$errBuf',
        );
        expect(stamp.existsSync(), c.expectPass);

        // 3. Also verify CLI fallback mode explicitly (`--sdk-version 3.11.0`)
        // against this SDK's `dart format` binary.
        final cliStamp = File('${caseDir.path}/cli_stamp');
        final cliOut = StringBuffer();
        final cliErr = StringBuffer();
        final int cliExit = await runFormatRequest(
          [
            '--dart',
            dartBin,
            '--sdk-version',
            '3.11.0',
            '--project',
            projDir.path,
            '--manifest',
            manifest.path,
            '--stamp',
            cliStamp.path,
            '--language-version',
            resolvedLv,
          ],
          outSink: cliOut,
          errSink: cliErr,
        );
        expect(
          cliExit == 0,
          c.expectPass,
          reason:
              'format_runner CLI fallback on SDK $sdkVersion (${c.name}): '
              'exit=$cliExit\n$cliOut\n$cliErr',
        );
        expect(cliStamp.existsSync(), c.expectPass);
      }
    }

    expect(
      seenSdkVersions.length,
      _sdkDartPaths.length,
      reason: 'Expected one distinct SDK version per SDK, got $seenSdkVersions',
    );
  });

  // The config fallback lives in the in-process formatter, which only the SDK
  // series of the vendored `package:dart_style` uses (`FORMATTER_SDK_SERIES`);
  // another listed SDK formats through its own `dart format`.
  final bool anyInProcess = _sdkDartPaths.any(
    (String d) => resolveFormatMode(_sdkVersionOf(d), 'latest').inProcess,
  );
  test(
    'a repeated check still sees a file that stopped being formatted',
    skip: anyInProcess ? null : 'no listed SDK is formatted in process',
    () async {
      // The worker remembers files it found formatted; an edit to one, or a
      // different page width, must be checked again.
      final String dartBin = _sdkDartPaths.firstWhere(
        (String d) => resolveFormatMode(_sdkVersionOf(d), 'latest').inProcess,
      );
      final String sdkVersion = _sdkVersionOf(dartBin);
      final projDir = Directory('${_tmp.path}/repeat/proj')
        ..createSync(recursive: true);
      Directory('${projDir.path}/src/pkg/lib').createSync(recursive: true);
      final a = File('${projDir.path}/src/pkg/lib/a.dart')
        ..writeAsStringSync("void main() {\n  print('a');\n}\n");
      File('${projDir.path}/src/pkg/lib/b.dart')
          .writeAsStringSync("void b() {\n  print('b');\n}\n");
      final manifest = File('${_tmp.path}/repeat/manifest.txt')
        ..writeAsStringSync('src/pkg/lib/a.dart\nsrc/pkg/lib/b.dart\n');
      final stamp = File('${_tmp.path}/repeat/stamp');
      Future<(int, String)> check() async {
        final out = StringBuffer();
        final int code = await runFormatRequest(
          [
            '--dart',
            dartBin,
            '--sdk-version',
            sdkVersion,
            '--project',
            projDir.path,
            '--manifest',
            manifest.path,
            '--stamp',
            stamp.path,
            '--language-version',
            'latest',
          ],
          outSink: out,
          errSink: out,
        );
        return (code, out.toString());
      }

      expect((await check()).$1, 0);
      expect((await check()).$1, 0);
      a.writeAsStringSync("void main() {print('a');}\n");
      final (int code, String printed) = await check();
      expect(code, 1, reason: printed);
      expect(printed, contains('a.dart'));
      expect(printed, isNot(contains('b.dart')));
      a.writeAsStringSync("void main() {\n  print('a');\n}\n");
      expect((await check()).$1, 0);
      // A page width the earlier checks did not use: b.dart is checked again.
      File('${projDir.path}/src/pkg/analysis_options.yaml')
          .writeAsStringSync('formatter:\n  page_width: 10\n');
      final (int narrow, String narrowPrinted) = await check();
      expect(narrow, 1, reason: narrowPrinted);
      expect(narrowPrinted, contains('b.dart'));
    },
  );

  test(
    'an unreadable package config falls back to stock formatter options',
    skip: anyInProcess ? null : 'no listed SDK is formatted in process',
    () async {
      // Drives `findDirPackageConfig` with configs `findPackageConfig`
      // rejects: malformed JSON (`FormatException`) and a config version
      // from the future (`PackageConfigError`, an `ArgumentError`). Both
      // must fall back exactly like a config with no packages: the
      // `package:` include stays unresolvable, formatting runs at stock
      // defaults, and no error escapes `runFormatRequest`.
      final String dartBin = _sdkDartPaths.firstWhere(
        (String d) => resolveFormatMode(_sdkVersionOf(d), 'latest').inProcess,
      );
      final String sdkVersion = _sdkVersionOf(dartBin);
      final configs = <String, String>{
        'malformed': '{not json\n',
        'future_version': '{"configVersion": 999, "packages": []}',
        'empty': '{"configVersion": 2, "packages": []}',
      };
      for (final MapEntry<String, String> entry in configs.entries) {
        final caseDir = Directory('${_tmp.path}/bad_config_${entry.key}')
          ..createSync(recursive: true);
        final projDir = Directory('${caseDir.path}/proj')
          ..createSync(recursive: true);
        Directory('${projDir.path}/src/pkg/lib').createSync(recursive: true);
        Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
        File('${projDir.path}/.dart_tool/package_config.json')
            .writeAsStringSync(entry.value);
        File('${projDir.path}/src/pkg/analysis_options.yaml')
            .writeAsStringSync('include: package:fake_pkg/options.yaml\n');
        File('${projDir.path}/src/pkg/lib/a.dart')
            .writeAsStringSync("void main() {\n  print('hello');\n}\n");
        final manifest = File('${caseDir.path}/manifest.txt')
          ..writeAsStringSync('src/pkg/lib/a.dart\n');
        final stamp = File('${caseDir.path}/stamp');
        final outBuf = StringBuffer();
        final errBuf = StringBuffer();
        final int exit = await runFormatRequest(
          [
            '--dart',
            dartBin,
            '--sdk-version',
            sdkVersion,
            '--project',
            projDir.path,
            '--manifest',
            manifest.path,
            '--stamp',
            stamp.path,
            '--language-version',
            'latest',
          ],
          outSink: outBuf,
          errSink: errBuf,
        );
        expect(
          exit,
          1,
          reason:
              '${entry.key}: an unresolvable package include warns and fails '
              'the check\n$outBuf\n$errBuf',
        );
        expect(
          errBuf.toString(),
          contains('Package resolution error'),
          reason:
              '${entry.key}: the config failure must surface as a '
              'resolution warning, not an escape\n$outBuf\n$errBuf',
        );
        expect(stamp.existsSync(), isFalse);
      }
    },
  );

  test('FormatCleanCache stores bounded LRU entries by digest', () {
    final cache = FormatCleanCache(maxEntries: 2);
    final Uint8List d1 = sha256Of(Uint8List.fromList([1]));
    final Uint8List d2 = sha256Of(Uint8List.fromList([2]));
    final Uint8List d3 = sha256Of(Uint8List.fromList([3]));
    final Uint8List d1Edited = sha256Of(Uint8List.fromList([9]));

    cache.put('a.dart', d1);
    cache.put('b.dart', d2);
    // Hitting a.dart refreshes it to MRU so b.dart is evicted next.
    expect(cache.hit('a.dart', d1), isTrue);
    expect(cache.hit('a.dart', d1Edited), isFalse);

    cache.put('c.dart', d3);
    expect(cache.hit('b.dart', d2), isFalse);
    expect(cache.hit('a.dart', d1), isTrue);
    expect(cache.hit('c.dart', d3), isTrue);

    cache.remove('a.dart');
    expect(cache.hit('a.dart', d1), isFalse);
  });

  test(
    'persistent worker answers a failing request and logs to stderr',
    skip: _toolDillPath.isEmpty ? 'format_runner worker not in runfiles' : null,
    () async {
      final Process proc = await Process.start(_defaultAotRuntime(), [
        _toolDillPath,
        '--persistent_worker',
      ]);
      final Future<String> stderrFuture = proc.stderr
          .transform(utf8.decoder)
          .join();
      // A `@`-file that does not exist: param expansion throws before any
      // formatting runs, exercising the worker's top-level handler.
      proc.stdin.add(
        _requestFrameForTest(['@${_tmp.path}/no-such-param-file.txt'], 3),
      );
      await proc.stdin.flush();
      final (
        int code,
        String output,
        int requestId,
      ) = await _readResponseForTest(proc.stdout)
          .timeout(const Duration(minutes: 2));
      expect(requestId, 3);
      expect(code, 1);
      expect(output, contains('unhandled exception'));
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      expect(await stderrFuture, contains('unhandled exception'));
    },
  );

  test(
    'multiplex AOT worker handles concurrent requests and caches clean digests',
    skip: _toolDillPath.isEmpty ? 'format_runner worker not in runfiles' : null,
    () async {
      final String sdkVersion = _sdkVersionOf(_defaultDartPath);
      final List<String> reqs = [];
      for (final name in ['p1', 'p2']) {
        final proj = '${_tmp.path}/$name';
        Directory('$proj/src/lib').createSync(recursive: true);
        File('$proj/src/lib/a.dart').writeAsStringSync('void $name() {}\n');
        File('$proj/manifest.txt').writeAsStringSync('src/lib/a.dart\n');
        reqs.add(proj);
      }
      List<String> argsFor(String proj, String stampName) => [
        '--dart',
        _defaultDartPath,
        '--sdk-version',
        sdkVersion,
        '--project',
        proj,
        '--manifest',
        '$proj/manifest.txt',
        '--stamp',
        '$proj/$stampName',
        '--language-version',
        'latest',
      ];

      final Process proc = await Process.start(_defaultAotRuntime(), [
        '--old_gen_heap_size=512',
        _toolDillPath,
        '--persistent_worker',
      ]);
      // Queue two concurrent requests back-to-back, then a repeat of p1.
      proc.stdin.add(_requestFrameForTest(argsFor(reqs[0], 's1'), 10));
      proc.stdin.add(_requestFrameForTest(argsFor(reqs[1], 's1'), 11));
      proc.stdin.add(_requestFrameForTest(argsFor(reqs[0], 's2'), 12));
      await proc.stdin.flush();
      await proc.stdin.close();

      final List<Uint8List> rawFrames = await WorkerFrames(proc.stdout)
          .toList()
          .timeout(const Duration(minutes: 2));
      expect(await proc.exitCode, 0);
      final got = <(int, int)>[];
      for (final frame in rawFrames) {
        final reader = WorkerReader(frame);
        var exitCode = 0;
        var requestId = 0;
        while (!reader.isDone) {
          final int tag = reader.varint();
          switch (tag >> 3) {
            case 1:
              exitCode = reader.varint();
            case 3:
              requestId = reader.varint();
            default:
              reader.skip(tag & 7);
          }
        }
        got.add((requestId, exitCode));
      }
      expect(got, unorderedEquals([(10, 0), (11, 0), (12, 0)]));
      expect(File('${reqs[0]}/s2').existsSync(), isTrue);
    },
  );

  group('--format-options', () {
    test('extracts include, formatter, and analyzer.enable-experiment and strips lint keys', () {
      final List<int> a = extractFormatOptionsBytes(
        utf8.encode('''
# Comment one
include: package:lints/recommended.yaml
formatter:
  page_width: 100
  trailing_commas: preserve
analyzer:
  enable-experiment:
    - inline-class
  errors:
    unused_import: error
  exclude:
    - "lib/gen/**"
linter:
  rules:
    - prefer_single_quotes
'''),
      );
      final List<int> b = extractFormatOptionsBytes(
        utf8.encode('''
# Different comment!
include: package:lints/recommended.yaml
formatter:
  trailing_commas: preserve
  page_width: 100
analyzer:
  errors:
    unused_import: ignore
  exclude:
    - "other/**"
  enable-experiment:
    - inline-class
linter:
  rules:
    - avoid_print
    - always_declare_return_types
custom_section:
  foo: bar
'''),
      );
      expect(a, equals(b));
      final decoded = jsonDecode(utf8.decode(a)) as Map<String, Object?>;
      expect(decoded, {
        'include': 'package:lints/recommended.yaml',
        'formatter': {'page_width': 100, 'trailing_commas': 'preserve'},
        'analyzer': {
          'enable-experiment': ['inline-class'],
        },
      });
    });

    test('empty, comment-only, and lint-only options normalize to identical empty JSON', () {
      final List<int> empty = extractFormatOptionsBytes(utf8.encode(''));
      final List<int> commentOnly = extractFormatOptionsBytes(
        utf8.encode('# comment\n'),
      );
      final List<int> lintOnly = extractFormatOptionsBytes(
        utf8.encode('''
analyzer:
  errors:
    avoid_print: error
linter:
  rules:
    - avoid_print
'''),
      );
      expect(utf8.decode(empty), '{}\n');
      expect(commentOnly, equals(empty));
      expect(lintOnly, equals(empty));
    });

    test('preserves list include and scalar enable-experiment', () {
      final List<int> out = extractFormatOptionsBytes(
        utf8.encode('''
include:
  - ../base.yaml
  - package:lints/core.yaml
analyzer:
  enable-experiment: dot-shorthands
'''),
      );
      final decoded = jsonDecode(utf8.decode(out)) as Map<String, Object?>;
      expect(decoded, {
        'include': ['../base.yaml', 'package:lints/core.yaml'],
        'analyzer': {'enable-experiment': 'dot-shorthands'},
      });
    });

    test('copies non-map YAML, malformed YAML, .inf, non-string keys, and bad UTF-8 verbatim', () {
      final cases = <List<int>>[
        utf8.encode('- item_one\n- item_two\n'),
        utf8.encode('just a scalar string\n'),
        utf8.encode('formatter:\n  page_width: [\n'),
        utf8.encode('formatter:\n  page_width: .inf\n'),
        utf8.encode('formatter:\n  page_width: .nan\n'),
        utf8.encode('formatter:\n  1: 2\n'),
        <int>[0xff, 0xfe, 0x00],
      ];
      for (final raw in cases) {
        expect(extractFormatOptionsBytes(Uint8List.fromList(raw)), raw);
      }
    });

    test(
      'one-shot mode writes multiple stand-ins and validates args',
      () async {
        final in1 = File('${_tmp.path}/in/a/analysis_options.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'formatter:\n  page_width: 40\nlinter:\n  rules: []\n',
          );
        final in2 = File('${_tmp.path}/in/b/analysis_options.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('- not_a_map\n');
        final out1 = '${_tmp.path}/out/a/analysis_options.yaml';
        final out2 = '${_tmp.path}/out/b/analysis_options.yaml';

        final outBuf = StringBuffer();
        final errBuf = StringBuffer();
        final int rc = await runFormatRequest(
          ['--format-options', in1.path, out1, in2.path, out2],
          outSink: outBuf,
          errSink: errBuf,
        );
        expect(rc, 0, reason: '$errBuf');
        expect(jsonDecode(File(out1).readAsStringSync()), {
          'formatter': {'page_width': 40},
        });
        expect(File(out2).readAsStringSync(), '- not_a_map\n');

        final errOdd = StringBuffer();
        expect(
          await runFormatRequest(
            ['--format-options', in1.path],
            outSink: StringBuffer(),
            errSink: errOdd,
          ),
          64,
        );
        expect(errOdd.toString(), contains('IN OUT'));

        final errEmpty = StringBuffer();
        expect(
          await runFormatRequest(
            ['--format-options'],
            outSink: StringBuffer(),
            errSink: errEmpty,
          ),
          64,
        );

        final errMissing = StringBuffer();
        expect(
          await runFormatRequest(
            ['--format-options', '${_tmp.path}/missing.yaml', out1],
            outSink: StringBuffer(),
            errSink: errMissing,
          ),
          1,
        );
      },
    );

    test(
      'format_runner subprocess handles --format-options via @params file',
      skip: _toolDillPath.isEmpty ? 'format_runner not in runfiles' : null,
      () {
        final inFile = File('${_tmp.path}/sub_in.yaml')
          ..writeAsStringSync(
            'formatter:\n  page_width: 50\nlinter:\n  rules:\n    - avoid_print\n',
          );
        final outFile = File('${_tmp.path}/sub_out/analysis_options.yaml');
        final params = File('${_tmp.path}/params.txt')
          ..writeAsStringSync(
            '--format-options\n${inFile.path}\n${outFile.path}\n',
          );
        final ProcessResult res = Process.runSync(_defaultAotRuntime(), [
          _toolDillPath,
          '@${params.path}',
        ]);
        expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
        expect(jsonDecode(outFile.readAsStringSync()), {
          'formatter': {'page_width': 50},
        });
      },
    );

    test(
      'format_runner honors formatter, include, and enable-experiment from stand-ins',
      skip: anyInProcess ? null : 'no listed SDK is formatted in process',
      () async {
        final String dartBin = _sdkDartPaths.firstWhere(
          (String d) => resolveFormatMode(_sdkVersionOf(d), 'latest').inProcess,
        );
        final String sdkVersion = _sdkVersionOf(dartBin);

        Future<(int, String, String)> runWithOptions(
          String name, {
          required String rawRootYaml,
          required String dartCode,
          String? rawSubYaml,
          String? rulesetYaml,
        }) async {
          final caseDir = Directory('${_tmp.path}/e2e_$name')
            ..createSync(recursive: true);
          final rawRoot = File('${caseDir.path}/raw_root.yaml')
            ..writeAsStringSync(rawRootYaml);
          final projDir = Directory('${caseDir.path}/proj')
            ..createSync(recursive: true);
          Directory('${projDir.path}/src/sub/lib').createSync(recursive: true);
          Directory('${projDir.path}/.dart_tool').createSync(recursive: true);

          final packages = <Object?>[];
          if (rulesetYaml != null) {
            final rulesetDir = Directory('${caseDir.path}/ruleset/lib')
              ..createSync(recursive: true);
            File('${rulesetDir.path}/options.yaml')
                .writeAsStringSync(rulesetYaml);
            packages.add({
              'name': 'my_ruleset',
              'rootUri': Uri.directory('${caseDir.path}/ruleset').toString(),
              'packageUri': 'lib/',
            });
          }
          File('${projDir.path}/.dart_tool/package_config.json')
              .writeAsStringSync(
                jsonEncode({'configVersion': 2, 'packages': packages}),
              );

          final pairs = <String>[
            rawRoot.path,
            '${projDir.path}/src/analysis_options.yaml',
          ];
          final relFiles = <String>['analysis_options.yaml', 'sub/lib/a.dart'];
          if (rawSubYaml != null) {
            final rawSub = File('${caseDir.path}/raw_sub.yaml')
              ..writeAsStringSync(rawSubYaml);
            pairs.addAll([
              rawSub.path,
              '${projDir.path}/src/sub/analysis_options.yaml',
            ]);
            relFiles.add('sub/analysis_options.yaml');
          }
          expect(
            await runFormatRequest(
              ['--format-options', ...pairs],
              outSink: StringBuffer(),
              errSink: StringBuffer(),
            ),
            0,
          );

          File('${projDir.path}/src/sub/lib/a.dart')
              .writeAsStringSync(dartCode);
          File('${projDir.path}/.dart_tool/src_manifest.txt')
              .writeAsStringSync('${relFiles.join('\n')}\n');
          final manifest = File('${caseDir.path}/manifest.txt')
            ..writeAsStringSync('src/sub/lib/a.dart\n');
          final stamp = File('${caseDir.path}/stamp');
          final out = StringBuffer();
          final err = StringBuffer();
          final int rc = await runFormatRequest(
            [
              '--dart',
              dartBin,
              '--sdk-version',
              sdkVersion,
              '--project',
              projDir.path,
              '--manifest',
              manifest.path,
              '--stamp',
              stamp.path,
              '--language-version',
              'latest',
            ],
            outSink: out,
            errSink: err,
          );
          return (rc, out.toString(), err.toString());
        }

        // 1. Direct `formatter:` settings (`page_width` + `trailing_commas`).
        const wideLine =
            "void main() {\n  print('a moderately long string literal');\n}\n";
        final (int widePass, _, _) = await runWithOptions(
          'formatter_wide',
          rawRootYaml: 'formatter:\n  page_width: 80\nlinter:\n  rules: []\n',
          dartCode: wideLine,
        );
        expect(widePass, 0);

        final (int narrowFail, String narrowOut, _) = await runWithOptions(
          'formatter_narrow',
          rawRootYaml: 'formatter:\n  page_width: 20\nlinter:\n  rules: []\n',
          dartCode: wideLine,
        );
        expect(narrowFail, 1);
        expect(narrowOut, contains('Changed sub/lib/a.dart'));

        // 2. `include:` chain (relative + `package:` URI).
        final (int incFail, String incOut, _) = await runWithOptions(
          'include_chain',
          rawRootYaml: 'include: package:my_ruleset/options.yaml\n',
          rawSubYaml: 'include: ../analysis_options.yaml\n',
          rulesetYaml: 'formatter:\n  trailing_commas: preserve\n',
          dartCode: 'void f(int a) {}\n',
        );
        expect(incFail, 0, reason: incOut);

        final (
          int incPreserveFail,
          String incPreserveOut,
          _,
        ) = await runWithOptions(
          'include_chain_changed',
          rawRootYaml: 'include: package:my_ruleset/options.yaml\n',
          rawSubYaml: 'include: ../analysis_options.yaml\n',
          rulesetYaml: 'formatter:\n  trailing_commas: automate\n',
          dartCode: 'void f(\n  int a,\n) {}\n',
        );
        expect(incPreserveFail, 1);
        expect(incPreserveOut, contains('Changed sub/lib/a.dart'));

        // 3. `analyzer: enable-experiment` reaches `format_runner`.
        final (int expWarnRc, _, String expWarnErr) = await runWithOptions(
          'enable_experiment_bad_entry',
          rawRootYaml: 'analyzer:\n  enable-experiment:\n    - 123\n',
          dartCode: 'void main() {}\n',
        );
        expect(expWarnRc, 1);
        expect(expWarnErr, contains('enable-experiment'));

        // 4. Fallback verbatim copy (`.inf`) surfaces the same warning.
        final (int infRc, _, String infErr) = await runWithOptions(
          'verbatim_inf',
          rawRootYaml:
              'formatter:\n  page_width: .inf\n  trailing_commas: bad\n',
          dartCode: 'void main() {}\n',
        );
        expect(infRc, 1);
        expect(infErr, contains('trailing_commas'));
      },
    );
  });
}

void _writeVarintForTest(BytesBuilder out, int value) {
  var rest = value;
  while (rest >= 0x80) {
    out.addByte((rest & 0x7f) | 0x80);
    rest >>= 7;
  }
  out.addByte(rest);
}

/// One framed `WorkRequest` carrying [arguments] as request [requestId].
Uint8List _requestFrameForTest(List<String> arguments, int requestId) {
  final message = BytesBuilder();
  for (final argument in arguments) {
    message.addByte(0x0a);
    final Uint8List bytes = utf8.encode(argument);
    _writeVarintForTest(message, bytes.length);
    message.add(bytes);
  }
  message.addByte(0x18);
  _writeVarintForTest(message, requestId);
  final frame = BytesBuilder();
  final Uint8List payload = message.toBytes();
  _writeVarintForTest(frame, payload.length);
  frame.add(payload);
  return frame.toBytes();
}

/// Reads one framed `WorkResponse` as (exit code, output, request id).
Future<(int, String, int)> _readResponseForTest(
  Stream<List<int>> source,
) async {
  final buf = <int>[];
  var pos = 0;
  final it = StreamIterator<List<int>>(source);
  Future<int> byte() async {
    while (pos >= buf.length) {
      if (!await it.moveNext()) {
        throw StateError('worker stdout ended mid-response');
      }
      buf.addAll(it.current);
    }
    return buf[pos++];
  }

  Future<int> varint() async {
    var result = 0;
    var shift = 0;
    while (true) {
      final int b = await byte();
      result |= (b & 0x7f) << shift;
      if (b < 0x80) return result;
      shift += 7;
    }
  }

  Future<Uint8List> bytes(int n) async {
    final out = <int>[];
    while (out.length < n) {
      out.add(await byte());
    }
    return Uint8List.fromList(out);
  }

  final Uint8List payload = await bytes(await varint());
  var exitCode = 0;
  var output = '';
  var requestId = 0;
  var p = 0;
  int v() {
    var r = 0;
    var s = 0;
    while (true) {
      final int b = payload[p++];
      r |= (b & 0x7f) << s;
      if (b < 0x80) return r;
      s += 7;
    }
  }

  while (p < payload.length) {
    switch (v()) {
      case 0x08:
        exitCode = v();
      case 0x12:
        final int n = v();
        output = utf8.decode(payload.sublist(p, p + n));
        p += n;
      case 0x18:
        requestId = v();
      default:
        throw StateError('unexpected WorkResponse field');
    }
  }
  return (exitCode, output, requestId);
}
