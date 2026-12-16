import 'dart:convert';
import 'dart:io';

import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'analyzer_summary.dart' show runSingleRequest;
import 'private_home.dart';

typedef _Outcome = ({int code, String out, String err, String? stamp});

void main(List<String> args) {
  final rf = Runfiles.create();
  final String runner = rf.rlocation(args[0]);
  final String defaultDart = rf.rlocation(args[1]);
  final String dart312 = rf.rlocation(args[2]);
  final String sdkDir = File(Platform.resolvedExecutable).parent.parent.path;
  late Directory tmp;
  late String sdkSummary;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('analysis_engine_parity_test_');
    sdkSummary = p.join(tmp.path, 'sdk.sum');
    final err = StringBuffer();
    final int code = await runSingleRequest(
      ['sdk', '--sdk', sdkDir, '--out', sdkSummary],
      outSink: err,
      errSink: err,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );
    expect(code, 0, reason: '$err');
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  Directory stageProject(
    String name, {
    required Map<String, String> srcFiles,
    bool writeManifest = true,
    String? languageVersion = '3.12',
  }) {
    final base = Directory(p.join(tmp.path, name))..createSync(recursive: true);
    final project = Directory(p.join(base.path, '$name.proj'))
      ..createSync(recursive: true);
    File(p.join(project.path, 'pubspec.yaml'))
        .writeAsStringSync('name: app\nenvironment:\n  sdk: "^3.12.0"\n');
    File(p.join(project.path, 'analysis_options.yaml'))
        .writeAsStringSync('# rules_dart: staged project root\n');
    File(p.join(project.path, '.dart_tool', 'package_config.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'app',
              'rootUri': '../src',
              'packageUri': 'lib/',
              'languageVersion': ?languageVersion,
            },
          ],
        }),
      );
    final srcManifest = <String>[];
    for (final MapEntry(:key, :value) in srcFiles.entries) {
      File(p.join(project.path, 'src', key))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(value);
      srcManifest.add(key);
    }
    if (writeManifest) {
      File(p.join(project.path, '.dart_tool', 'src_manifest.txt'))
          .writeAsStringSync('${srcManifest.join('\n')}\n');
    }
    return project;
  }

  Future<_Outcome> runSummary(
    Directory project,
    String source, {
    bool fatalInfos = true,
    bool fatalWarnings = true,
  }) async {
    final stamp = File(
      p.join(project.parent.path, 'summary_${fatalInfos}_$fatalWarnings.stamp'),
    );
    if (stamp.existsSync()) stamp.deleteSync();
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runSingleRequest(
      [
        'analyze',
        '--sdk',
        sdkDir,
        '--sdk-summary',
        sdkSummary,
        '--project',
        project.path,
        '--stamp',
        stamp.path,
        if (fatalInfos) '--fatal-infos' else '--no-fatal-infos',
        if (!fatalWarnings) '--no-fatal-warnings',
        '--source',
        source,
      ],
      outSink: out,
      errSink: err,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );
    return (
      code: code,
      out: out.toString(),
      err: err.toString(),
      stamp: stamp.existsSync() ? stamp.readAsStringSync() : null,
    );
  }

  _Outcome runRunner(
    Directory project,
    String source, {
    bool fatalInfos = true,
    bool fatalWarnings = true,
  }) {
    final stamp = File(
      p.join(project.parent.path, 'runner_${fatalInfos}_$fatalWarnings.stamp'),
    );
    if (stamp.existsSync()) stamp.deleteSync();
    final ProcessResult res = withPrivateHome(
      'parity_runner_',
      (env) => Process.runSync(
        Platform.resolvedExecutable,
        [
          runner,
          '--dart',
          defaultDart,
          '--project',
          project.path,
          '--stamp',
          stamp.path,
          if (fatalInfos) '--fatal-infos' else '--no-fatal-infos',
          if (!fatalWarnings) '--no-fatal-warnings',
          '--source',
          source,
        ],
        environment: env,
        includeParentEnvironment: false,
      ),
    );
    return (
      code: res.exitCode,
      out: res.stdout as String,
      err: res.stderr as String,
      stamp: stamp.existsSync() ? stamp.readAsStringSync() : null,
    );
  }

  _Outcome runDart312Analyze(
    Directory project, {
    bool fatalInfos = true,
    bool fatalWarnings = true,
  }) {
    final ProcessResult res = withPrivateHome(
      'parity_312_',
      (env) => Process.runSync(
        dart312,
        [
          'analyze',
          if (fatalInfos) '--fatal-infos',
          if (!fatalWarnings) '--no-fatal-warnings',
          project.path,
        ],
        environment: env,
        includeParentEnvironment: false,
      ),
    );
    return (
      code: res.exitCode,
      out: res.stdout as String,
      err: res.stderr as String,
      stamp: null,
    );
  }

  Future<List<({String name, _Outcome res})>> runAllEngines(
    Directory project,
    String source, {
    bool fatalInfos = true,
    bool fatalWarnings = true,
  }) async => [
    (
      name: 'analyzer_summary',
      res: await runSummary(
        project,
        source,
        fatalInfos: fatalInfos,
        fatalWarnings: fatalWarnings,
      ),
    ),
    (
      name: 'analyze_runner',
      res: runRunner(
        project,
        source,
        fatalInfos: fatalInfos,
        fatalWarnings: fatalWarnings,
      ),
    ),
    (
      name: 'dart_3_12_analyze',
      res: runDart312Analyze(
        project,
        fatalInfos: fatalInfos,
        fatalWarnings: fatalWarnings,
      ),
    ),
  ];

  group('unknown lint rule parity', () {
    test(
      'direct unknown lint fails by default and warns under non-fatal',
      () async {
        final Directory project = stageProject(
          'unknown_direct',
          srcFiles: {
            'analysis_options.yaml':
                'linter:\n  rules:\n    - unknown_lint_rule_for_parity\n',
            'lib/main.dart': 'int value() => 1;\n',
          },
        );

        for (final (:name, :res) in await runAllEngines(
          project,
          'src/lib/main.dart',
        )) {
          expect(res.code, isNonZero, reason: name);
          expect(
            '${res.out}${res.err}',
            allOf(
              contains('undefined_lint'),
              contains('unknown_lint_rule_for_parity'),
            ),
            reason: name,
          );
          expect(res.stamp, isNull, reason: name);
        }

        for (final (:name, :res) in await runAllEngines(
          project,
          'src/lib/main.dart',
          fatalInfos: false,
          fatalWarnings: false,
        )) {
          expect(res.code, 0, reason: '$name: ${res.out}\n${res.err}');
          expect(
            '${res.out}${res.err}',
            contains('undefined_lint'),
            reason: name,
          );
          if (name != 'dart_3_12_analyze') {
            expect(res.stamp, contains('undefined_lint'), reason: name);
          }
        }
      },
    );

    test(
      'included unknown lint emits included_file_warning in all engines',
      () async {
        final Directory project = stageProject(
          'unknown_included',
          srcFiles: {
            'analysis_options.yaml': 'include: shared.yaml\n',
            'shared.yaml':
                'linter:\n  rules:\n    - unknown_included_lint_rule\n',
            'lib/main.dart': 'int value() => 1;\n',
          },
        );

        for (final (:name, :res) in await runAllEngines(
          project,
          'src/lib/main.dart',
        )) {
          expect(res.code, isNonZero, reason: name);
          expect(
            '${res.out}${res.err}',
            allOf(
              contains('included_file_warning'),
              contains('unknown_included_lint_rule'),
            ),
            reason: name,
          );
        }
      },
    );

    test('ignoring undefined_lint suppresses unknown lint warning', () async {
      final Directory project = stageProject(
        'unknown_ignored',
        srcFiles: {
          'analysis_options.yaml':
              'analyzer:\n'
              '  errors:\n'
              '    undefined_lint: ignore\n'
              'linter:\n'
              '  rules:\n'
              '    - unknown_lint_rule_for_parity\n',
          'lib/main.dart': 'int value() => 1;\n',
        },
      );

      for (final (:name, :res) in await runAllEngines(
        project,
        'src/lib/main.dart',
      )) {
        expect(res.code, 0, reason: '$name: ${res.out}\n${res.err}');
        expect(
          '${res.out}${res.err}',
          isNot(contains('undefined_lint')),
          reason: name,
        );
        if (name != 'dart_3_12_analyze') {
          expect(res.stamp, 'analyzed\n', reason: name);
        }
      }
    });

    test(
      'analyzer_summary checks analysis_options.yaml without src_manifest',
      () async {
        final Directory project = stageProject(
          'unknown_no_manifest',
          writeManifest: false,
          srcFiles: {
            'analysis_options.yaml':
                'linter:\n  rules:\n    - unknown_lint_no_manifest\n',
            'lib/main.dart': 'int value() => 1;\n',
          },
        );
        final _Outcome res = await runSummary(project, 'src/lib/main.dart');
        expect(res.code, isNonZero);
        expect(
          '${res.out}${res.err}',
          allOf(
            contains('undefined_lint'),
            contains('unknown_lint_no_manifest'),
          ),
        );
      },
    );
  });

  group('enable-experiment parity', () {
    test(
      'variance experiment allows covariant class type parameters',
      () async {
        final Directory withoutExp = stageProject(
          'exp_without',
          languageVersion: null,
          srcFiles: {
            'analysis_options.yaml': 'linter:\n  rules: []\n',
            'lib/main.dart': 'class Box<out T> {}\n',
          },
        );
        for (final (:name, :res) in await runAllEngines(
          withoutExp,
          'src/lib/main.dart',
        )) {
          expect(res.code, isNonZero, reason: name);
        }

        final Directory withExp = stageProject(
          'exp_with',
          languageVersion: null,
          srcFiles: {
            'analysis_options.yaml':
                'analyzer:\n  enable-experiment:\n    - variance\n',
            'lib/main.dart': 'class Box<out T> {}\n',
          },
        );
        for (final (:name, :res) in await runAllEngines(
          withExp,
          'src/lib/main.dart',
        )) {
          expect(res.code, 0, reason: '$name: ${res.out}\n${res.err}');
        }
      },
    );
  });

  group('strict-casts parity', () {
    test('strict-casts rejects implicit dynamic downcast', () async {
      final Directory off = stageProject(
        'strict_casts_off',
        srcFiles: {
          'analysis_options.yaml': 'linter:\n  rules: []\n',
          'lib/main.dart': 'int f(dynamic x) => x;\n',
        },
      );
      for (final (:name, :res) in await runAllEngines(
        off,
        'src/lib/main.dart',
      )) {
        expect(res.code, 0, reason: '$name: ${res.out}\n${res.err}');
      }

      final Directory on = stageProject(
        'strict_casts_on',
        srcFiles: {
          'analysis_options.yaml':
              'analyzer:\n  language:\n    strict-casts: true\n',
          'lib/main.dart': 'int f(dynamic x) => x;\n',
        },
      );
      for (final (:name, :res) in await runAllEngines(
        on,
        'src/lib/main.dart',
      )) {
        expect(res.code, isNonZero, reason: name);
        expect(
          '${res.out}${res.err}',
          contains('return_of_invalid_type'),
          reason: name,
        );
      }
    });
  });

  group('analyzer errors severity remap parity', () {
    test(
      'remaps lints to error, warning, info, and ignore consistently',
      () async {
        // error: fails even when fatalWarnings and fatalInfos are false.
        final Directory asError = stageProject(
          'remap_error',
          srcFiles: {
            'analysis_options.yaml':
                'analyzer:\n'
                '  errors:\n'
                '    avoid_print: error\n'
                'linter:\n'
                '  rules:\n'
                '    - avoid_print\n',
            'lib/main.dart': "void f() {\n  print('hi');\n}\n",
          },
        );
        for (final (:name, :res) in await runAllEngines(
          asError,
          'src/lib/main.dart',
          fatalInfos: false,
          fatalWarnings: false,
        )) {
          expect(res.code, isNonZero, reason: name);
          expect('${res.out}${res.err}', contains('error -'), reason: name);
          expect('${res.out}${res.err}', contains('avoid_print'), reason: name);
        }

        // warning: fails under fatalWarnings, passes under --no-fatal-warnings.
        final Directory asWarning = stageProject(
          'remap_warning',
          srcFiles: {
            'analysis_options.yaml':
                'analyzer:\n'
                '  errors:\n'
                '    avoid_print: warning\n'
                'linter:\n'
                '  rules:\n'
                '    - avoid_print\n',
            'lib/main.dart': "void f() {\n  print('hi');\n}\n",
          },
        );
        for (final (:name, :res) in await runAllEngines(
          asWarning,
          'src/lib/main.dart',
          fatalInfos: false,
        )) {
          expect(res.code, isNonZero, reason: name);
          expect('${res.out}${res.err}', contains('warning -'), reason: name);
        }
        for (final (:name, :res) in await runAllEngines(
          asWarning,
          'src/lib/main.dart',
          fatalInfos: false,
          fatalWarnings: false,
        )) {
          expect(res.code, 0, reason: '$name: ${res.out}\n${res.err}');
          expect('${res.out}${res.err}', contains('warning -'), reason: name);
        }

        // info: dead_code demoted to info passes under --no-fatal-infos.
        final Directory asInfo = stageProject(
          'remap_info',
          srcFiles: {
            'analysis_options.yaml':
                'analyzer:\n  errors:\n    dead_code: info\n',
            'lib/main.dart': 'int f() {\n  return 1;\n  return 2;\n}\n',
          },
        );
        for (final (:name, :res) in await runAllEngines(
          asInfo,
          'src/lib/main.dart',
        )) {
          expect(res.code, isNonZero, reason: name);
          expect('${res.out}${res.err}', contains('info -'), reason: name);
        }
        for (final (:name, :res) in await runAllEngines(
          asInfo,
          'src/lib/main.dart',
          fatalInfos: false,
        )) {
          expect(res.code, 0, reason: '$name: ${res.out}\n${res.err}');
          expect('${res.out}${res.err}', contains('info -'), reason: name);
        }

        // ignore: passes cleanly even with --fatal-infos.
        final Directory asIgnore = stageProject(
          'remap_ignore',
          srcFiles: {
            'analysis_options.yaml':
                'analyzer:\n'
                '  errors:\n'
                '    avoid_print: ignore\n'
                'linter:\n'
                '  rules:\n'
                '    - avoid_print\n',
            'lib/main.dart': "void f() {\n  print('hi');\n}\n",
          },
        );
        for (final (:name, :res) in await runAllEngines(
          asIgnore,
          'src/lib/main.dart',
        )) {
          expect(res.code, 0, reason: '$name: ${res.out}\n${res.err}');
          expect(
            '${res.out}${res.err}',
            isNot(contains('avoid_print')),
            reason: name,
          );
          if (name != 'dart_3_12_analyze') {
            expect(res.stamp, 'analyzed\n', reason: name);
          }
        }
      },
    );
  });
}
