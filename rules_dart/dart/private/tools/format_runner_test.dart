import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pub_semver/pub_semver.dart';
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'format_memory.dart';
import 'format_options.dart' show extractFormatOptionsBytes;
import 'format_runner.dart'
    show FormatMode, resolveFormatMode, runFormatRequest;
import 'lib/worker_timing.dart';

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
      final memory = FormatMemory();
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
          memory: memory,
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

  test('FormatMemory holds a bounded number of files, the last used ones', () {
    final memory = FormatMemory(maxEntries: 2);
    final Uint8List d1 = sha256Of(Uint8List.fromList([1]));
    final Uint8List d2 = sha256Of(Uint8List.fromList([2]));
    final Uint8List d3 = sha256Of(Uint8List.fromList([3]));

    memory
      ..put('a.dart', d1, setting: 's')
      ..put('b.dart', d2, setting: 's');
    // Asking for a.dart refreshes it, so b.dart goes next.
    expect(memory.isClean('a.dart', d1, setting: 's'), isTrue);
    expect(memory.isClean('a.dart', d3, setting: 's'), isFalse);
    expect(memory.isClean('a.dart', d1, setting: 'other'), isFalse);
    expect(memory.isClean('a.dart', d1, options: 's'), isFalse);
    expect(memory.isClean('a.dart', d1), isFalse);

    memory.put('c.dart', d3, options: 'o');
    expect(memory.length, 2);
    expect(memory.isClean('b.dart', d2, setting: 's'), isFalse);
    expect(memory.isClean('a.dart', d1, setting: 's'), isTrue);
    expect(memory.isClean('c.dart', d3, options: 'o'), isTrue);

    memory.remove('a.dart');
    expect(memory.isClean('a.dart', d1, setting: 's'), isFalse);
    // Nothing known of what decided the verdict: nothing to remember.
    memory.put('a.dart', d1);
    expect(memory.length, 1);
  });

  test('inputsAsNamed finds the inputs of arguments with stripped paths', () {
    final Uint8List one = utf8.encode('1');
    final Uint8List two = utf8.encode('2');
    final sent = {
      'bazel-out/k8-fastbuild/bin/a.dart': one,
      'bazel-out/k8-fastbuild/bin/b.dart': one,
      'bazel-out/k8-opt/bin/b.dart': one,
      'bazel-out/k8-fastbuild/bin/c.dart': one,
      'bazel-out/k8-opt/bin/c.dart': two,
      'lib/d.dart': two,
    };
    expect(inputsAsNamed(sent, 'bazel-out/k8-fastbuild/bin/x'), same(sent));
    expect(inputsAsNamed(sent, 'bazel-out/cfg/bin/x'), {
      'bazel-out/cfg/bin/a.dart': one,
      'bazel-out/cfg/bin/b.dart': one,
      'bazel-out/cfg/bin/c.dart': isEmpty,
      'lib/d.dart': two,
    });
  });

  group('a worker remembers', timeout: const Timeout(Duration(minutes: 3)), () {
    for (final String dart in _sdkDartPaths) {
      final String version = _sdkVersionOf(dart);
      final bool inProcess = resolveFormatMode(version, 'latest').inProcess;
      group('with SDK $version', () => _memoryTests(dart, inProcess));
    }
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
    'a worker process takes the digests of its requests',
    timeout: const Timeout(Duration(minutes: 3)),
    skip: _toolDillPath.isEmpty ? 'format_runner worker not in runfiles' : null,
    () async {
      final Process proc = await Process.start(_defaultAotRuntime(), [
        _toolDillPath,
        '--persistent_worker',
        '--worker-timing',
      ], workingDirectory: _tmp.path);
      final answers = StreamIterator<Uint8List>(WorkerFrames(proc.stdout));
      final Future<String> log = proc.stderr.transform(utf8.decoder).join();
      // As the worker sees it from its working directory; with stripped paths
      // Bazel names the inputs by another folder than the arguments.
      String relative(String path) => path.replaceAll('${_tmp.path}/', '');
      var id = 0;
      for (final String dart in _sdkDartPaths) {
        for (final configuration in ['k8-fastbuild', 'cfg']) {
          final folder = 'bazel-out/$configuration/bin/p${id + 1}';
          final package = _Package('p${id + 1}', dart, folder: folder)
            ..option('analysis_options.yaml', '{}\n')
            ..source('pkg/lib/a.dart', _clean)
            ..source('pkg/lib/b.dart', _clean);
          for (final String b in [_clean, 'void g() {}\n']) {
            package.write('pkg/lib/b.dart', b);
            final ({List<String> args, Map<String, Uint8List> inputs}) asked =
                package.request();
            final layout = File('${package.root}/layout');
            layout.writeAsStringSync(relative(layout.readAsStringSync()));
            proc.stdin.add(
              _requestFrameForTest(
                [for (final String arg in asked.args) relative(arg)],
                ++id,
                inputs: {
                  for (final MapEntry(key: path, value: digest)
                      in asked.inputs.entries)
                    relative(path).replaceFirst('/cfg/', '/k8-fastbuild/'):
                        digest,
                },
              ),
            );
            await proc.stdin.flush();
            // One answer before the next edit.
            expect(await answers.moveNext(), isTrue);
          }
        }
      }
      await proc.stdin.close();
      expect(await answers.moveNext(), isFalse);
      expect(await proc.exitCode, 0);
      expect(
        [
          for (final RegExpMatch m in RegExp(
            r'files=(\d+) remembered=(\d+) checked=(\d+) exit=(\d+)',
          ).allMatches(await log))
            m[0],
        ],
        [
          for (var i = 0; i < 2 * _sdkDartPaths.length; i++) ...[
            'files=2 remembered=0 checked=2 exit=0',
            'files=2 remembered=1 checked=1 exit=0',
          ],
        ],
      );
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

const _clean = 'void f() {}\n';
const _dirty = 'void  f( ) { }\n';
const _wide = "void f() {\n  print('a moderately long string literal');\n}\n";
const _commas = 'void f(\n  int a,\n) {}\n';
const _narrow = 'void f(\n  int first,\n  int second,\n) {}\n';
const _width80 = 'formatter: {page_width: 80}\n';
const _width20 = 'formatter: {page_width: 20}\n';

/// A package as Bazel hands it to a `DartFormat` worker: sources and options
/// files somewhere, a layout manifest, and a digest for every input.
class _Package {
  _Package(this.name, this.dart, {String? folder})
    : root = '${_tmp.path}/${folder ?? name}' {
    Directory(root).createSync(recursive: true);
  }

  final String name;
  final String root;
  String dart;
  String languageVersion = 'latest';
  String? sdkVersion;

  /// The SDK, which every package has among its inputs, and its digest.
  String sdkPath = 'external/sdk/dart';
  String? sdkDigest = '5d' * 32;

  /// The files to check and the options files, by short path.
  final Set<String> sources = {};
  final Set<String> options = {};

  /// Where an options file is staged, if not at its short path.
  final Map<String, String> staged = {};

  /// More files of the package, exec path and short path.
  final List<(String, String)> more = [];

  /// What Bazel sends for a file instead of its digest; null sends an empty
  /// one.
  final Map<String, String?> sent = {};

  /// Bazel's `--digest_function`.
  Uint8List Function(Uint8List bytes) digestFunction = sha256Of;

  /// Whether Bazel sends anything at all.
  bool digests = true;

  String path(String short) => '$root/in/$short';

  void write(String short, String text) {
    File(path(short))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  void source(String short, String text) {
    sources.add(short);
    write(short, text);
  }

  void option(String short, String text) {
    options.add(short);
    write(short, text);
  }

  /// The digest of [bytes] as Bazel sends it.
  String digestOf(Uint8List bytes) => [
    for (final int b in digestFunction(bytes))
      b.toRadixString(16).padLeft(2, '0'),
  ].join();

  ({List<String> args, Map<String, Uint8List> inputs}) request() {
    final List<String> files = [...sources, ...options];
    File('$root/layout').writeAsStringSync(
      [
        'name\t$name',
        'sdk\t3.13.0',
        'named\t0',
        'origin\ttest',
        'pkg\t$name\tpkg\t3.0\t\t',
        for (final f in files) 'file\t${path(f)}\t${staged[f] ?? f}\t\t0',
        for (final f in sources) 'own\t${path(f)}\t$f',
        for (final f in options) 'options\t${path(f)}\t${staged[f] ?? f}',
        for (final (path, f) in more) ...[
          'file\t$path\t$f\t\t0',
          'own\t$path\t$f',
        ],
        '',
      ].join('\n'),
    );
    File('$root/manifest')
        .writeAsStringSync([for (final f in sources) 'src/$f\n'].join());
    final inputs = <String, Uint8List>{};
    if (digests) {
      inputs[sdkPath] = utf8.encode(sdkDigest ?? '');
      for (final f in files) {
        final String? digest = sent.containsKey(f)
            ? sent[f]
            : digestOf(File(path(f)).readAsBytesSync());
        inputs[path(f)] = utf8.encode(digest ?? '');
      }
      for (final (path, _) in more) {
        inputs[path] = utf8.encode(digestOf(File(path).readAsBytesSync()));
      }
      // Bazel names the file of the arguments after the stamp.
      File('$root/stamp-0.params').writeAsStringSync(sources.join());
      for (final f in ['layout', 'manifest', 'stamp-0.params']) {
        inputs['$root/$f'] = utf8.encode(
          digestOf(File('$root/$f').readAsBytesSync()),
        );
      }
    }
    return (
      args: [
        '--dart',
        dart,
        '--sdk-version',
        sdkVersion ?? _sdkVersionOf(dart),
        '--layout',
        '$root/layout',
        '--project',
        '$root/stage/$name.proj',
        '--manifest',
        '$root/manifest',
        '--stamp',
        '$root/stamp',
        '--language-version',
        languageVersion,
      ],
      inputs: inputs,
    );
  }

  /// The exit code, what was printed (without the time it took) and whether
  /// the stamp was written.
  Future<(int, String, bool)> _run(
    FormatMemory? memory,
    WorkerTiming? timing,
  ) async {
    final stamp = File('$root/stamp');
    if (stamp.existsSync()) stamp.deleteSync();
    final ({List<String> args, Map<String, Uint8List> inputs}) asked =
        request();
    final out = StringBuffer();
    final int code = await runFormatRequest(
      asked.args,
      outSink: out,
      errSink: out,
      memory: memory,
      inputs: asked.inputs,
      timing: timing,
    );
    expect(Directory('$root/stage/$name.proj').existsSync(), isFalse);
    final String said = out.toString().replaceAll(
      RegExp('in [0-9.]+ seconds'),
      'in some seconds',
    );
    return (code, said, stamp.existsSync());
  }

  /// Checks the package with [memory] and expects just what a check without
  /// any memory gives, [remembered] files taken from it, the exit code [code]
  /// and [says] in the output.
  Future<void> check(
    FormatMemory memory, {
    required int remembered,
    int code = 0,
    List<String> says = const [],
  }) async {
    final (int, String, bool) whole = await _run(null, null);
    final timing = WorkerTiming('test');
    final (int, String, bool) answer = await _run(memory, timing);
    expect(answer, whole);
    expect(answer.$1, code, reason: answer.$2);
    for (final text in says) {
      expect(answer.$2, contains(text));
    }
    expect(timing.line(), contains(' files=${sources.length} '));
    expect(timing.line(), contains(' remembered=$remembered '));
  }
}

void _memoryTests(String dart, bool inProcess) {
  late _Package package;
  late FormatMemory memory;
  setUp(() {
    memory = FormatMemory();
    package = _Package('p', dart)
      ..option('analysis_options.yaml', '{}\n')
      ..source('pkg/lib/a.dart', _clean)
      ..source('pkg/lib/b.dart', _clean)
      ..source('pkg/lib/sub/c.dart', _clean);
  });

  test('clean files, and checks an edited and a new one only', () async {
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 3);
    package.write('pkg/lib/b.dart', 'void g() {}\n');
    await package.check(memory, remembered: 2);
    package.source('pkg/lib/d.dart', _clean);
    await package.check(memory, remembered: 3);
    await package.check(memory, remembered: 4);
  });

  test('no file that is not formatted, asked twice in a row', () async {
    await package.check(memory, remembered: 0);
    package.write('pkg/lib/b.dart', _dirty);
    for (var i = 0; i < 2; i++) {
      await package.check(
        memory,
        remembered: 2,
        code: 1,
        says: ['Changed pkg/lib/b.dart', 'Formatted 3 files (1 changed)'],
      );
    }
    package.write('pkg/lib/b.dart', _clean);
    await package.check(memory, remembered: inProcess ? 2 : 3);
  });

  test('without changing the order or the numbers of what is said', () async {
    // Enough files for several calls of `dart format`.
    for (var i = 100; i < 260; i++) {
      package.source('pkg/lib/a_name_of_some_length_$i.dart', _clean);
    }
    await package.check(memory, remembered: 0);
    for (final i in [101, 180, 181, 259]) {
      package.write('pkg/lib/a_name_of_some_length_$i.dart', _dirty);
    }
    package.write('pkg/lib/a_name_of_some_length_182.dart', 'void f( {\n');
    await package.check(memory, remembered: 158, code: 1);
    await package.check(memory, remembered: 158, code: 1);
  });

  test('the page width, trailing commas and a nearer options file', () async {
    package
      ..write('pkg/lib/a.dart', _wide)
      ..write('pkg/lib/sub/c.dart', _commas)
      ..write(
        'analysis_options.yaml',
        'formatter: {trailing_commas: preserve}',
      );
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 3);

    package.write('analysis_options.yaml', '{}');
    await package.check(
      memory,
      remembered: 0,
      code: 1,
      says: ['Changed pkg/lib/sub/c.dart'],
    );
    package.write('analysis_options.yaml', 'formatter: {page_width: 20}');
    await package.check(
      memory,
      remembered: 0,
      code: 1,
      says: ['Changed pkg/lib/a.dart'],
    );
    package
      ..write('pkg/lib/sub/c.dart', _clean)
      ..write('analysis_options.yaml', '{}');
    await package.check(memory, remembered: 0);
    package.option(
      'pkg/lib/analysis_options.yaml',
      '{"formatter": {"page_width": 20}}',
    );
    await package.check(
      memory,
      remembered: 0,
      code: 1,
      says: ['Changed pkg/lib/a.dart'],
    );
  });

  test('the language version, and that of a comment', () async {
    package
      ..write('pkg/lib/a.dart', _commas)
      ..languageVersion = '3.6';
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 3);
    package.languageVersion = 'latest';
    await package.check(
      memory,
      remembered: 0,
      code: 1,
      says: ['Changed pkg/lib/a.dart'],
    );
    package.write('pkg/lib/a.dart', '// @dart=3.6\n$_commas');
    await package.check(memory, remembered: inProcess ? 2 : 0);
    package.write('pkg/lib/a.dart', '// @dart=3.8\n$_commas');
    await package.check(memory, remembered: 2, code: 1);
  });

  test('nothing across another SDK', () async {
    await package.check(memory, remembered: 0);
    // The same version, built again.
    package.sdkDigest = '5e' * 32;
    await package.check(memory, remembered: inProcess ? 3 : 0);
    package.sdkVersion = '3.11.0';
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 3);
    // With the same language version, and nothing else to tell them apart.
    package.languageVersion = '3.8';
    await package.check(memory, remembered: 0);
    package.sdkVersion = '3.12.0';
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 3);
  });

  test('nothing when an options file is staged elsewhere', () async {
    package
      ..write('pkg/lib/a.dart', _wide)
      ..option('pkg/lib/narrow.yaml', 'formatter: {page_width: 20}');
    await package.check(memory, remembered: 0);
    package.staged['pkg/lib/narrow.yaml'] = 'pkg/lib/analysis_options.yaml';
    await package.check(
      memory,
      remembered: 0,
      code: 1,
      says: ['Changed pkg/lib/a.dart'],
    );
  });

  test('no file that vanished', () async {
    await package.check(memory, remembered: 0);
    package.sent['pkg/lib/b.dart'] = package.digestOf(utf8.encode(_clean));
    File(package.path('pkg/lib/b.dart')).deleteSync();
    for (var i = 0; i < 2; i++) {
      await package.check(
        memory,
        remembered: 2,
        // `dart format` reports a missing file and succeeds.
        code: inProcess ? 1 : 0,
        says: ['No file or directory found at'],
      );
    }
  });

  test('no file with a syntax error', () async {
    package.write('pkg/lib/b.dart', 'void f( {\n');
    for (var i = 0; i < 2; i++) {
      await package.check(
        memory,
        remembered: inProcess && i > 0 ? 2 : 0,
        code: 1,
        says: ['Could not format', 'pkg/lib/b.dart'],
      );
    }
  });

  test('no file whose options warn', () async {
    // Two directories read the same options and miss the same file, which is
    // named once.
    package
      ..option('pkg/lib/analysis_options.yaml', 'include: ../../gone.yaml\n')
      ..source('pkg/test/d.dart', _clean);
    for (var i = 0; i < 2; i++) {
      await package.check(
        memory,
        // In process, one is known by its options, once they are read.
        remembered: inProcess && i > 0 ? 4 : 0,
        code: 1,
        says: ['Warning: '],
      );
    }
    package.sources.removeAll(['pkg/lib/a.dart', 'pkg/lib/b.dart']);
    await package.check(
      memory,
      remembered: inProcess ? 2 : 0,
      code: 1,
      says: ['Warning: '],
    );
  });

  test('no file with a digest that is missing, empty or unknown', () async {
    package.digests = false;
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 0);
    package
      ..digests = true
      ..sdkDigest = null;
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: inProcess ? 3 : 0);
    memory = FormatMemory();
    package
      ..sdkDigest = '5d' * 32
      ..sent['pkg/lib/a.dart'] = null
      ..sent['pkg/lib/b.dart'] = 'ab' * 32;
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 1);
    package.write('pkg/lib/b.dart', _dirty);
    await package.check(memory, remembered: 1, code: 1);
  });

  test('files by SHA-256 or BLAKE3, none saved during the build', () async {
    // The digest function of the server changes between two requests.
    for (final (String name, Uint8List Function(Uint8List) digestFunction) in [
      ('SHA-256', sha256Of),
      ('BLAKE3', blake3Of),
      ('SHA-256 again', sha256Of),
    ]) {
      printOnFailure(name);
      package.digestFunction = digestFunction;
      await package.check(memory, remembered: 0);
      await package.check(memory, remembered: 3);
      // Bazel looked at the text that is not formatted, this reads the other.
      package
        ..write('pkg/lib/b.dart', 'void g() {}\n')
        ..sent['pkg/lib/b.dart'] = package.digestOf(utf8.encode(_dirty));
      await package.check(memory, remembered: 2);
      // The file is put back: the digest is right again.
      package.sent.clear();
      package.write('pkg/lib/b.dart', _dirty);
      await package.check(
        memory,
        remembered: 2,
        code: 1,
        says: ['Changed pkg/lib/b.dart'],
      );
      package.write('pkg/lib/b.dart', _clean);
    }
  });

  test('the first of two files with one short path', () async {
    // A generated file beside a source of the same name: only the first one
    // listed is in the project, and neither is written to.
    final generated = File('${package.root}/gen/b.dart')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(_dirty);
    package.more.add((generated.path, 'pkg/lib/b.dart'));
    await package.check(memory, remembered: 0);
    await package.check(memory, remembered: 3);
    package.write('pkg/lib/b.dart', 'void g() {}\n');
    await package.check(memory, remembered: 2);
    expect(generated.readAsStringSync(), _dirty);
  });

  test('nothing under options saved after Bazel looked at them', () async {
    package
      ..option('analysis_options.yaml', _width80)
      ..source('pkg/lib/a.dart', _narrow);
    await package.check(
      memory,
      remembered: 0,
      code: 1,
      says: ['Changed pkg/lib/a.dart'],
    );
    // The options change while the build runs: Bazel sends the old digest.
    package
      ..write('pkg/lib/a.dart', '$_narrow// 1\n')
      ..write('analysis_options.yaml', _width20)
      ..sent['analysis_options.yaml'] = package.digestOf(utf8.encode(_width80));
    await package.check(memory, remembered: 0);
    // And they are put back.
    package.sent.clear();
    package.write('analysis_options.yaml', _width80);
    for (var i = 0; i < 2; i++) {
      package.write('pkg/lib/b.dart', '$_clean// $i\n');
      await package.check(
        memory,
        remembered: inProcess && i > 0 ? 1 : 0,
        code: 1,
        says: ['Changed pkg/lib/a.dart'],
      );
    }
  });

  test('nothing with an SDK that is a source of the workspace', () async {
    package.sdkPath = 'tools/sdk/dart';
    await package.check(memory, remembered: 0);
    // In process, the options tell that the formatter would do the same.
    await package.check(memory, remembered: inProcess ? 3 : 0);
  });

  test('each package on its own', () async {
    final other = _Package('q', dart)
      ..option('analysis_options.yaml', 'formatter: {page_width: 20}')
      ..source('pkg/lib/a.dart', _clean)
      ..source('pkg/lib/b.dart', _wide);
    await package.check(memory, remembered: 0);
    await other.check(memory, remembered: 0, code: 1);
    package.write('pkg/lib/b.dart', _wide);
    await package.check(memory, remembered: 2);
    await package.check(memory, remembered: 3);
  });

  group('when `dart format`', () {
    /// A `dart` that runs [before] and then the real one.
    String script(String before) {
      final file = File('${_tmp.path}/sdk/bin/dart')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n$before\nexec "$dart" "\$@"\n');
      Process.runSync('chmod', ['+x', file.path]);
      return file.path;
    }

    test('fails without a summary, says what a whole check says', () async {
      final fail = File('${_tmp.path}/fail');
      package
        ..sdkVersion = '3.11.0'
        ..languageVersion = _latestOf(dart)
        ..dart = script(
          '[ ! -e "${fail.path}" ] || { echo "out of \$# arguments"; exit 3; }',
        );
      await package.check(memory, remembered: 0);
      await package.check(memory, remembered: 3);
      package.write('pkg/lib/b.dart', 'void g() {}\n');
      fail.writeAsStringSync('');
      for (var i = 0; i < 2; i++) {
        // The two that are known were checked again all the same.
        await package.check(
          memory,
          remembered: 2,
          code: 1,
          says: ['out of 7 arguments'],
        );
      }
      fail.deleteSync();
      await package.check(memory, remembered: 2);
    });

    test('reads options that change, gets the ones that were read', () async {
      final String options = package.path('analysis_options.yaml');
      package
        ..sdkVersion = '3.11.0'
        ..languageVersion = _latestOf(dart)
        ..option('analysis_options.yaml', _width80)
        ..write('pkg/lib/b.dart', _narrow)
        ..dart = script("printf '$_width20' > '$options'");
      final ({List<String> args, Map<String, Uint8List> inputs}) asked = package
          .request();
      final out = StringBuffer();
      final int code = await runFormatRequest(
        asked.args,
        outSink: out,
        errSink: out,
        memory: memory,
        inputs: asked.inputs,
      );
      expect(File(options).readAsStringSync(), _width20);
      expect(code, 1, reason: '$out');
      expect('$out', contains('Changed pkg/lib/b.dart'));
      expect(memory.length, 0);
    });

    test('reads a file that changes, remembers what it read', () async {
      final String b = package.path('pkg/lib/b.dart');
      package
        ..sdkVersion = '3.11.0'
        ..languageVersion = _latestOf(dart)
        ..write('pkg/lib/b.dart', _dirty)
        ..dart = script("printf 'void f() {}\\n' > '$b'");
      final ({List<String> args, Map<String, Uint8List> inputs}) asked = package
          .request();
      final out = StringBuffer();
      final int code = await runFormatRequest(
        asked.args,
        outSink: out,
        errSink: out,
        memory: memory,
        inputs: asked.inputs,
      );
      expect(code, 1, reason: '$out');
      expect(File(b).readAsStringSync(), _clean);
      expect(
        memory.length,
        0,
        reason: 'the bytes named by the digest are not formatted',
      );
    });
  }, skip: Platform.isWindows ? 'needs a shell script' : null);
}

/// The `<major>.<minor>` of the SDK whose `dart` is [dart].
String _latestOf(String dart) =>
    resolveFormatMode(_sdkVersionOf(dart), 'latest').languageVersion;

void _writeVarintForTest(BytesBuilder out, int value) {
  var rest = value;
  while (rest >= 0x80) {
    out.addByte((rest & 0x7f) | 0x80);
    rest >>= 7;
  }
  out.addByte(rest);
}

/// One framed `WorkRequest` carrying [arguments] as request [requestId].
Uint8List _requestFrameForTest(
  List<String> arguments,
  int requestId, {
  Map<String, Uint8List> inputs = const {},
}) {
  final message = BytesBuilder();
  void field(BytesBuilder out, int tag, List<int> bytes) {
    out.addByte(tag);
    _writeVarintForTest(out, bytes.length);
    out.add(bytes);
  }

  for (final argument in arguments) {
    field(message, 0x0a, utf8.encode(argument));
  }
  for (final MapEntry(key: path, value: digest) in inputs.entries) {
    final input = BytesBuilder();
    field(input, 0x0a, utf8.encode(path));
    field(input, 0x12, digest);
    field(message, 0x12, input.toBytes());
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
