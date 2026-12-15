import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analyzer_summary.dart' show runCachedRequest, runSingleRequest;

typedef _StagedProject = ({
  Directory project,
  String source,
  String optionsPath,
});
typedef _RunOutcome = ({int code, String out, String err, String? stamp});

void main(List<String> args) {
  final rf = Runfiles.create();
  final String runner = rf.rlocation(args[0]);
  final String dartBin = rf.rlocation(args[1]);
  final String sdkDir = File(Platform.resolvedExecutable).parent.parent.path;
  late Directory tmp;
  late String sdkSummary;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('analysis_plugins_test_');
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

  String expectedWarning(String optionsFile, List<String> plugins) =>
      '$optionsFile lists analyzer plugins: ${plugins.join(', ')}.\n'
      'rules_dart does not run analyzer plugins, so their diagnostics are missing here.\n'
      'Set dart_analysis_config(ignore_plugins = True) to hide this.\n';

  /// Stages a project tree `<name>.proj` + `<name>.extpkgs` for both engines.
  _StagedProject stageProject(
    String name, {
    required Map<String, String> srcFiles,
    Map<String, String> extFiles = const {},
    bool includePubInPackageConfig = false,
  }) {
    final base = Directory(p.join(tmp.path, name))..createSync(recursive: true);
    final project = Directory(p.join(base.path, '$name.proj'))
      ..createSync(recursive: true);
    final extDir = Directory(p.join(base.path, '$name.extpkgs'))
      ..createSync(recursive: true);

    File(p.join(project.path, 'pubspec.yaml'))
        .writeAsStringSync('name: app\nenvironment:\n  sdk: "^3.12.0"\n');
    File(p.join(project.path, 'analysis_options.yaml'))
        .writeAsStringSync('# rules_dart: staged project root\n');

    final packages = <Map<String, String>>[
      {
        'name': 'app',
        'rootUri': '../src',
        'packageUri': 'lib/',
        'languageVersion': '3.12',
      },
      if (includePubInPackageConfig || extFiles.isNotEmpty)
        {
          'name': 'plugin_pkg',
          'rootUri': '../../$name.extpkgs/plugin_pkg',
          'packageUri': 'lib/',
          'languageVersion': '3.12',
        },
    ];
    File(p.join(project.path, '.dart_tool', 'package_config.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({'configVersion': 2, 'packages': packages}),
      );

    final srcManifest = <String>[];
    for (final MapEntry(:key, :value) in srcFiles.entries) {
      File(p.join(project.path, 'src', key))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(value);
      srcManifest.add(key);
    }
    File(p.join(project.path, '.dart_tool', 'src_manifest.txt'))
        .writeAsStringSync('${srcManifest.join('\n')}\n');

    final extManifest = <String>[];
    for (final MapEntry(:key, :value) in extFiles.entries) {
      File(p.join(extDir.path, 'plugin_pkg', key))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(value);
      extManifest.add('plugin_pkg/$key');
    }
    File(p.join(project.path, '.dart_tool', 'extpkgs_manifest.txt'))
        .writeAsStringSync('${extManifest.join('\n')}\n');

    return (
      project: project,
      source: 'src/lib/main.dart',
      optionsPath: p.join(project.path, 'src', 'analysis_options.yaml'),
    );
  }

  Future<_RunOutcome> runSummary(
    Directory project,
    String source, {
    bool ignorePlugins = false,
    bool fatalPlugins = false,
  }) async {
    final stamp = File(
      p.join(
        project.parent.path,
        'summary_${ignorePlugins}_$fatalPlugins.analyzed',
      ),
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
        '--fatal-infos',
        if (ignorePlugins) '--ignore-plugins',
        if (fatalPlugins) '--fatal-plugins',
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

  _RunOutcome runRunner(
    Directory project,
    String source, {
    bool ignorePlugins = false,
    bool fatalPlugins = false,
  }) {
    final stamp = File(
      p.join(
        project.parent.path,
        'runner_${ignorePlugins}_$fatalPlugins.analyzed',
      ),
    );
    if (stamp.existsSync()) stamp.deleteSync();
    final ProcessResult res = Process.runSync(
      Platform.resolvedExecutable,
      [
        runner,
        '--dart',
        dartBin,
        '--project',
        project.path,
        '--stamp',
        stamp.path,
        '--fatal-infos',
        if (ignorePlugins) '--ignore-plugins',
        if (fatalPlugins) '--fatal-plugins',
        '--source',
        source,
      ],
      environment: const {},
      includeParentEnvironment: false,
    );
    return (
      code: res.exitCode,
      out: res.stdout as String,
      err: res.stderr as String,
      stamp: stamp.existsSync() ? stamp.readAsStringSync() : null,
    );
  }

  for (final engine in ['analyzer_summary', 'analyze_runner']) {
    Future<_RunOutcome> invoke(
      Directory project,
      String source, {
      bool ignorePlugins = false,
      bool fatalPlugins = false,
    }) => engine == 'analyzer_summary'
        ? runSummary(
            project,
            source,
            ignorePlugins: ignorePlugins,
            fatalPlugins: fatalPlugins,
          )
        : Future.value(
            runRunner(
              project,
              source,
              ignorePlugins: ignorePlugins,
              fatalPlugins: fatalPlugins,
            ),
          );

    group(engine, () {
      test(
        'warns on top-level plugins map, passes, and writes report',
        () async {
          final _StagedProject staged = stageProject(
            '${engine}_top',
            srcFiles: {
              'analysis_options.yaml': 'plugins:\n  riverpod_lint: ^3.0.0\n',
              'lib/main.dart': 'int value() => 1;\n',
            },
          );
          final _RunOutcome res = await invoke(staged.project, staged.source);
          final String warning = expectedWarning('analysis_options.yaml', [
            'riverpod_lint',
          ]);
          expect(res.code, 0, reason: '${res.out}\n${res.err}');
          expect('${res.out}${res.err}', contains(warning));
          expect(res.stamp, isNotNull);
          expect(res.stamp, contains(warning));
        },
      );

      test(
        'follows relative and package: include chains for plugins',
        () async {
          final _StagedProject staged = stageProject(
            '${engine}_include',
            srcFiles: {
              'sub/analysis_options.yaml': 'include: ../shared.yaml\n',
              'shared.yaml': 'include: package:plugin_pkg/options.yaml\n',
              'sub/lib/main.dart': 'int value() => 1;\n',
            },
            extFiles: {
              'lib/options.yaml': 'plugins:\n  riverpod_lint: ^3.0.0\n',
            },
          );
          final _RunOutcome res = await invoke(
            staged.project,
            'src/sub/lib/main.dart',
          );
          final String warning = expectedWarning('sub/analysis_options.yaml', [
            'riverpod_lint',
          ]);
          expect(res.code, 0, reason: '${res.out}\n${res.err}');
          expect('${res.out}${res.err}', contains(warning));
          expect(res.stamp, contains(warning));
        },
      );

      test('ignore_plugins hides warning and keeps report clean', () async {
        final _StagedProject staged = stageProject(
          '${engine}_ignore',
          srcFiles: {
            'analysis_options.yaml': 'plugins:\n  riverpod_lint: ^3.0.0\n',
            'lib/main.dart': 'int value() => 1;\n',
          },
        );
        final _RunOutcome res = await invoke(
          staged.project,
          staged.source,
          ignorePlugins: true,
        );
        expect(res.code, 0, reason: '${res.out}\n${res.err}');
        expect('${res.out}${res.err}', isNot(contains('analyzer plugins')));
        expect(res.stamp, 'analyzed\n');
      });

      test(
        'fatal_plugins fails with warning text and writes no stamp',
        () async {
          final _StagedProject staged = stageProject(
            '${engine}_fatal',
            srcFiles: {
              'analysis_options.yaml': 'plugins:\n  riverpod_lint: ^3.0.0\n',
              'lib/main.dart': 'int value() => 1;\n',
            },
          );
          final _RunOutcome res = await invoke(
            staged.project,
            staged.source,
            fatalPlugins: true,
          );
          final String warning = expectedWarning('analysis_options.yaml', [
            'riverpod_lint',
          ]);
          expect(res.code, isNonZero);
          expect('${res.out}${res.err}', contains(warning));
          expect(res.stamp, isNull);
        },
      );

      test(
        'ignores empty plugins, empty map, and legacy analyzer: plugins:',
        () async {
          for (final (label, yaml) in [
            ('empty_value', 'plugins:\n'),
            ('null_value', 'plugins: null\n'),
            ('empty_map', 'plugins: {}\n'),
            (
              'legacy_analyzer_plugins',
              'analyzer:\n'
                  '  errors:\n'
                  '    analysis_options_deprecated_plugins: ignore\n'
                  '  plugins:\n'
                  '    - custom_lint\n',
            ),
            ('no_plugins', 'linter:\n  rules:\n    - avoid_print\n'),
          ]) {
            final _StagedProject staged = stageProject(
              '${engine}_$label',
              srcFiles: {
                'analysis_options.yaml': yaml,
                'lib/main.dart': 'int value() => 1;\n',
              },
            );
            final _RunOutcome res = await invoke(staged.project, staged.source);
            expect(res.code, 0, reason: '$label: ${res.out}\n${res.err}');
            expect(
              '${res.out}${res.err}',
              isNot(contains('analyzer plugins')),
              reason: label,
            );
            expect(res.stamp, 'analyzed\n', reason: label);
          }
        },
      );

      test('does not check analysis_options.yaml of pub packages', () async {
        final _StagedProject staged = stageProject(
          '${engine}_pub_pkg',
          srcFiles: {
            'analysis_options.yaml': 'linter:\n  rules:\n    - avoid_print\n',
            'lib/main.dart': 'int value() => 1;\n',
          },
          extFiles: {
            'analysis_options.yaml': 'plugins:\n  riverpod_lint: ^3.0.0\n',
            'lib/plugin_pkg.dart': 'int dep() => 1;\n',
          },
          includePubInPackageConfig: true,
        );
        final _RunOutcome res = await invoke(staged.project, staged.source);
        expect(res.code, 0, reason: '${res.out}\n${res.err}');
        expect('${res.out}${res.err}', isNot(contains('analyzer plugins')));
        expect(res.stamp, 'analyzed\n');
      });
    });
  }

  test('analyzer_summary session reuse preserves plugin warning and stamp', () async {
    final base = Directory(p.join(tmp.path, 'session_plugins'))
      ..createSync(recursive: true);
    final optionsFile = File(p.join(base.path, 'in', 'analysis_options.yaml'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('plugins:\n  riverpod_lint: ^3.0.0\n');
    final mainFile = File(p.join(base.path, 'in', 'lib', 'main.dart'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('int value() => 1;\n');
    final manifest = File(p.join(base.path, 'out', 'sess.layout'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        'name\tsess\n'
        'sdk\t3.14.0\n'
        'named\t0\n'
        'pkg\tapp\t\t3.12\t\n'
        'file\t${mainFile.path}\tlib/main.dart\t\t0\n'
        'file\t${optionsFile.path}\tanalysis_options.yaml\t\t0\n'
        'own\t${mainFile.path}\tlib/main.dart\n'
        'options\t${optionsFile.path}\tanalysis_options.yaml\n',
      );
    final String project = p.join(base.path, 'out', 'sess.proj');
    final stamp = File(p.join(base.path, 'out', 'sess.analyzed'));

    Map<String, Uint8List> computeDigests() => {
      for (final f in [optionsFile, mainFile, manifest, File(sdkSummary)])
        p.normalize(p.absolute(f.path)): Uint8List.fromList(
          sha256.convert(f.readAsBytesSync()).bytes,
        ),
    };

    final cache = AnalysisCache(
      maxBytes: 64 * 1024 * 1024,
      verify: true,
      sessionMinFiles: 1,
    );
    final List<String> args = [
      'analyze',
      '--sdk',
      sdkDir,
      '--sdk-summary',
      sdkSummary,
      '--layout',
      manifest.path,
      '--project',
      project,
      '--stamp',
      stamp.path,
      '--fatal-infos',
      '--source',
      'src/lib/main.dart',
    ];
    final String warning = expectedWarning('analysis_options.yaml', [
      'riverpod_lint',
    ]);

    final out1 = StringBuffer();
    final int code1 = await runCachedRequest(
      args,
      outSink: out1,
      errSink: out1,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
      analysisCache: cache,
      inputDigests: computeDigests(),
    );
    expect(code1, 0, reason: out1.toString());
    expect(out1.toString(), contains(warning));
    expect(stamp.readAsStringSync(), contains(warning));

    // Second request with body edit hits the open session and verifies parity.
    mainFile.writeAsStringSync('int value() => 2;\n');
    stamp.deleteSync();
    final out2 = StringBuffer();
    final int code2 = await runCachedRequest(
      args,
      outSink: out2,
      errSink: out2,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
      analysisCache: cache,
      inputDigests: computeDigests(),
    );
    expect(code2, 0, reason: out2.toString());
    expect(out2.toString(), contains(warning));
    expect(stamp.readAsStringSync(), contains(warning));
    await cache.clear();
  });
}
