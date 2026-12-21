import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:update_goldens/update_goldens.dart';

ProcessResult _result(int code, {String stdout = '', String stderr = ''}) =>
    ProcessResult(0, code, stdout, stderr);

String _buildOutput(String workspace, String rules) {
  final header = '# ${p.join(workspace, 'pkg', 'BUILD.bazel')}';
  return '$header\n$rules';
}

void main() {
  group('query text', () {
    test('selects both Flutter test rule kinds and defaults to //...', () {
      expect(
        goldenQuery(const <String>[]),
        r'kind("^(flutter_test|flutter_prebuilt_test) rule$", set(//...))',
      );
      expect(
        goldenQuery(const <String>['//app/...', '//widgets/...']),
        r'kind("^(flutter_test|flutter_prebuilt_test) rule$", '
        'set(//app/... //widgets/...))',
      );
    });
  });

  group('query output parsing', () {
    test('reads labels, tags, data, sources and main', () {
      const output = '''
# /workspace/app/BUILD.bazel
flutter_test(
  name = "widget_test",
  srcs = ["test/helper.dart"],
  main = "test/widget_test.dart",
  data = ["test/goldens/widget.png", "test/fixtures/data.json"],
  tags = ["manual", "no-golden-update"],
)
flutter_prebuilt_test(
  name = "prebuilt_test",
  data = ["test/goldens/prebuilt.png"],
  tags = [],
)
''';
      final List<GoldenTarget> targets = parseQueryBuildOutput(
        output,
        '/workspace',
      );
      expect(targets, hasLength(2));
      expect(targets[0].label, '//app:widget_test');
      expect(targets[0].main, 'test/widget_test.dart');
      expect(targets[0].srcs, ['test/helper.dart']);
      expect(targets[0].data, [
        'test/goldens/widget.png',
        'test/fixtures/data.json',
      ]);
      expect(targets[0].tags, ['manual', 'no-golden-update']);
      expect(targets[1].label, '//app:prebuilt_test');
      expect(targets[1].main, isNull);
      expect(targets[1].data, ['test/goldens/prebuilt.png']);
      expect(targets[1].tags, isEmpty);
    });

    test('keeps sub-package and external repository labels', () {
      const output = '''
# /workspace/golden_update/BUILD.bazel:10:14
flutter_test(
  name = "stale_1_test",
  data = ["goldens/stale_1.png"],
  tags = ["manual"],
)
# /bazel/output/external/repo/pkg/BUILD.bazel:3:1
flutter_prebuilt_test(
  name = "t",
  data = ["goldens/t.png"],
  tags = [],
)
''';
      final List<GoldenTarget> targets = parseQueryBuildOutput(
        output,
        '/workspace',
      );
      expect(
        targets.map((GoldenTarget target) => target.label),
        ['//golden_update:stale_1_test', '@repo//pkg:t'],
      );
    });
  });

  group('target selection', () {
    late Directory workspace;

    setUp(() {
      workspace = Directory.systemTemp.createTempSync('update_goldens_sel_');
      File(p.join(workspace.path, 'pkg', 'test', 'helper.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          'Future<void> helper() async {\n'
          "  await expectLater(find, matchesGoldenFile('goldens/helper.png'));\n"
          '}\n',
        );
      File(p.join(workspace.path, 'pkg', 'test', 'plain.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
    });

    tearDown(() {
      workspace.deleteSync(recursive: true);
    });

    const pngTarget = GoldenTarget(
      label: '//pkg:png_test',
      tags: <String>[],
      data: <String>['test/goldens/a.png'],
      srcs: <String>[],
      main: 'test/plain.dart',
    );
    const mainMatches = GoldenTarget(
      label: '//pkg:main_matches_test',
      tags: <String>[],
      data: <String>[],
      srcs: <String>[],
      main: 'test/helper.dart',
    );
    const srcMatches = GoldenTarget(
      label: '//pkg:src_matches_test',
      tags: <String>[],
      data: <String>[],
      srcs: <String>[':test/helper.dart'],
      main: 'test/plain.dart',
    );
    const noGolden = GoldenTarget(
      label: '//pkg:no_golden_test',
      tags: <String>[],
      data: <String>['test/fixtures/data.json'],
      srcs: <String>[],
      main: 'test/plain.dart',
    );
    const tagged = GoldenTarget(
      label: '//pkg:tagged_test',
      tags: <String>[skipGoldenUpdateTag],
      data: <String>['test/goldens/tagged.png'],
      srcs: <String>[],
      main: 'test/helper.dart',
    );

    test('keeps png data and matchesGoldenFile sources, drops tagged', () {
      final SelectionResult result = selectGoldenTargets(
        const <GoldenTarget>[
          pngTarget,
          mainMatches,
          srcMatches,
          noGolden,
          tagged,
        ],
        workspace: workspace.path,
        all: false,
      );
      expect(
        result.selected.map((GoldenTarget t) => t.label),
        ['//pkg:png_test', '//pkg:main_matches_test', '//pkg:src_matches_test'],
      );
      expect(result.skippedByTag, 1);
      expect(result.skippedWithoutGolden, 1);
    });

    test('--all includes targets without a discovered golden', () {
      final SelectionResult result = selectGoldenTargets(
        const <GoldenTarget>[
          pngTarget,
          mainMatches,
          srcMatches,
          noGolden,
          tagged,
        ],
        workspace: workspace.path,
        all: true,
      );
      expect(
        result.selected.map((GoldenTarget t) => t.label),
        [
          '//pkg:png_test',
          '//pkg:main_matches_test',
          '//pkg:src_matches_test',
          '//pkg:no_golden_test',
        ],
      );
      expect(result.skippedByTag, 1);
      expect(result.skippedWithoutGolden, 0);
    });

    test('selection keeps sub-package and external labels', () {
      final SelectionResult result = selectGoldenTargets(
        const <GoldenTarget>[
          GoldenTarget(
            label: '//golden_update:stale_1_test',
            tags: <String>['manual'],
            data: <String>['goldens/stale_1.png'],
            srcs: <String>[],
            main: 'stale_1_test.dart',
          ),
          GoldenTarget(
            label: '@repo//pkg:t',
            tags: <String>[],
            data: <String>[],
            srcs: <String>[':test/helper.dart'],
          ),
        ],
        workspace: workspace.path,
        all: false,
      );
      expect(
        result.selected.map((GoldenTarget target) => target.label),
        ['//golden_update:stale_1_test', '@repo//pkg:t'],
      );
      expect(result.skippedByTag, 0);
      expect(result.skippedWithoutGolden, 0);
    });
  });

  group('runUpdateGoldens', () {
    late Directory workspace;

    setUp(() {
      workspace = Directory.systemTemp.createTempSync('update_goldens_run_');
      File(p.join(workspace.path, 'pkg', 'test', 'matches_test.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          "void main() { matchesGoldenFile('goldens/m.png'); }\n",
        );
      File(p.join(workspace.path, 'pkg', 'test', 'plain_test.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('void main() {}\n');
    });

    tearDown(() {
      workspace.deleteSync(recursive: true);
    });

    test(
      'queries, builds once, runs each selected label, and reports changes',
      () async {
        final out = StringBuffer();
        final err = StringBuffer();
        final calls = <List<String>>[];
        final String queryOutput = _buildOutput(workspace.path, '''
flutter_test(
  name = "data_test",
  data = ["test/goldens/a.png"],
  main = "test/plain_test.dart",
  tags = [],
)
flutter_test(
  name = "source_test",
  data = [],
  main = "test/matches_test.dart",
  tags = ["manual"],
)
flutter_prebuilt_test(
  name = "prebuilt_test",
  data = ["test/goldens/prebuilt.png"],
  tags = [],
)
flutter_test(
  name = "tagged_test",
  data = ["test/goldens/tagged.png"],
  main = "test/matches_test.dart",
  tags = ["no-golden-update"],
)
flutter_test(
  name = "no_golden_test",
  data = ["test/fixtures/data.json"],
  main = "test/plain_test.dart",
  tags = [],
)
''');
        final int code = await runUpdateGoldens(
          const <String>[
            '--bazel-arg=--config=ci',
            '--bazel-arg=--keep_going',
            '//pkg/...',
          ],
          environment: <String, String>{
            'BUILD_WORKSPACE_DIRECTORY': workspace.path,
            'BAZEL': '/custom/bazel',
          },
          out: out,
          err: err,
          runner:
              (
                String executable,
                List<String> arguments, {
                String? workingDirectory,
              }) async {
                calls.add(<String>[executable, ...arguments]);
                expect(workingDirectory, workspace.path);
                if (executable == 'git') {
                  expect(arguments, [
                    'status',
                    '--porcelain',
                    '--',
                    '*.png',
                  ]);
                  return _result(
                    0,
                    stdout:
                        ' M pkg/test/goldens/a.png\n'
                        ' M pkg/test/goldens/prebuilt.png\n',
                  );
                }
                expect(executable, '/custom/bazel');
                if (arguments.first == 'query') {
                  expect(arguments, [
                    'query',
                    '--output=build',
                    '--config=ci',
                    '--keep_going',
                    goldenQuery(const <String>['//pkg/...']),
                  ]);
                  return _result(0, stdout: queryOutput);
                }
                if (arguments.first == 'build') {
                  expect(arguments, [
                    'build',
                    '--config=ci',
                    '--keep_going',
                    '//pkg:data_test',
                    '//pkg:source_test',
                    '//pkg:prebuilt_test',
                  ]);
                  return _result(0, stdout: 'build output\n');
                }
                if (arguments.first == 'run') {
                  final String label = arguments[3];
                  expect(arguments, [
                    'run',
                    '--config=ci',
                    '--keep_going',
                    label,
                    '--',
                    '--update-goldens',
                  ]);
                  return _result(0, stdout: 'updated $label\n');
                }
                fail('unexpected command: $arguments');
              },
        );
        expect(code, 0);
        expect(err.toString(), isEmpty);
        final output = out.toString();
        expect(
          output,
          contains('skipped 1 target(s) tagged no-golden-update'),
        );
        expect(
          output,
          contains('skipped 1 target(s) without a golden'),
        );
        expect(output, contains('build output'));
        expect(output, contains('Changed images:'));
        expect(output, contains('  pkg/test/goldens/a.png'));
        expect(output, contains('  pkg/test/goldens/prebuilt.png'));
        expect(output, contains('Failed targets:'));
        expect(output, contains('  (none)'));
        expect(
          calls
              .where((List<String> c) => c[1] == 'run')
              .map((List<String> c) => c[4]),
          ['//pkg:data_test', '//pkg:source_test', '//pkg:prebuilt_test'],
        );
        expect(
          calls
              .expand((List<String> c) => c)
              .where(
                (String arg) =>
                    arg.contains('tagged_test') ||
                    arg.contains('no_golden_test'),
              ),
          isEmpty,
        );
      },
    );

    test('lists failed targets, continues, and exits 1', () async {
      final out = StringBuffer();
      final err = StringBuffer();
      final runLabels = <String>[];
      final String queryOutput = _buildOutput(workspace.path, '''
flutter_test(
  name = "failing_test",
  data = ["test/goldens/failing.png"],
  main = "test/plain_test.dart",
  tags = [],
)
flutter_test(
  name = "good_test",
  data = ["test/goldens/good.png"],
  main = "test/plain_test.dart",
  tags = [],
)
''');
      final int code = await runUpdateGoldens(
        const <String>['//pkg/...'],
        environment: <String, String>{
          'BUILD_WORKSPACE_DIRECTORY': workspace.path,
        },
        out: out,
        err: err,
        runner:
            (
              String executable,
              List<String> arguments, {
              String? workingDirectory,
            }) async {
              if (executable == 'git') {
                return _result(
                  0,
                  stdout: ' M pkg/test/goldens/good.png\n',
                );
              }
              expect(executable, 'bazel');
              if (arguments.first == 'query') {
                return _result(0, stdout: queryOutput);
              }
              if (arguments.first == 'build') return _result(0);
              if (arguments.first == 'run') {
                final String label = arguments[1];
                runLabels.add(label);
                if (label == '//pkg:failing_test') {
                  return _result(2, stderr: 'failed for another reason\n');
                }
                return _result(0);
              }
              fail('unexpected command: $arguments');
            },
      );
      expect(code, 1);
      expect(runLabels, ['//pkg:failing_test', '//pkg:good_test']);
      final output = out.toString();
      expect(output, contains('Changed images:'));
      expect(output, contains('  pkg/test/goldens/good.png'));
      expect(output, contains('Failed targets:'));
      expect(output, contains('  //pkg:failing_test'));
      expect(output, isNot(contains('  //pkg:good_test')));
      expect(err.toString(), contains('failed for another reason'));
      expect(
        err.toString(),
        contains('update_goldens: //pkg:failing_test failed (exit 2)'),
      );
    });

    test('omits changed images outside a git repository', () async {
      final out = StringBuffer();
      final String queryOutput = _buildOutput(workspace.path, '''
flutter_test(
  name = "failing_test",
  data = ["test/goldens/failing.png"],
  main = "test/plain_test.dart",
  tags = [],
)
''');
      final int code = await runUpdateGoldens(
        const <String>['//pkg/...'],
        environment: <String, String>{
          'BUILD_WORKSPACE_DIRECTORY': workspace.path,
        },
        out: out,
        err: StringBuffer(),
        runner:
            (
              String executable,
              List<String> arguments, {
              String? workingDirectory,
            }) async {
              if (executable == 'git') {
                return _result(128, stderr: 'not a git repository\n');
              }
              if (arguments.first == 'query') {
                return _result(0, stdout: queryOutput);
              }
              if (arguments.first == 'build') return _result(0);
              if (arguments.first == 'run') return _result(0);
              fail('unexpected command: $arguments');
            },
      );
      expect(code, 0);
      expect(out.toString(), isNot(contains('Changed images:')));
      expect(out.toString(), contains('Failed targets:'));
    });

    test('skips tests without goldens unless --all is passed', () async {
      final String queryOutput = _buildOutput(workspace.path, '''
flutter_test(
  name = "plain_test",
  data = ["test/fixtures/data.json"],
  main = "test/plain_test.dart",
  tags = [],
)
''');
      Future<({int code, String out, List<List<String>> bazelCalls})> run(
        List<String> args,
      ) async {
        final out = StringBuffer();
        final bazelCalls = <List<String>>[];
        final int code = await runUpdateGoldens(
          args,
          environment: <String, String>{
            'BUILD_WORKSPACE_DIRECTORY': workspace.path,
          },
          out: out,
          err: StringBuffer(),
          runner:
              (
                String executable,
                List<String> arguments, {
                String? workingDirectory,
              }) async {
                if (executable == 'git') return _result(0);
                bazelCalls.add(<String>[executable, ...arguments]);
                if (arguments.first == 'query') {
                  return _result(0, stdout: queryOutput);
                }
                return _result(0);
              },
        );
        return (code: code, out: out.toString(), bazelCalls: bazelCalls);
      }

      final ({int code, String out, List<List<String>> bazelCalls}) skipped =
          await run(const <String>['//pkg/...']);
      expect(skipped.code, 0);
      expect(
        skipped.out,
        contains('skipped 1 target(s) without a golden'),
      );
      expect(
        skipped.bazelCalls.map((List<String> c) => c[1]),
        ['query'],
      );

      final ({int code, String out, List<List<String>> bazelCalls}) all =
          await run(const <String>['--all', '//pkg/...']);
      expect(all.code, 0);
      expect(all.out, isNot(contains('without a golden')));
      expect(
        all.bazelCalls.map((List<String> c) => c[1]),
        ['query', 'build', 'run'],
      );
    });
  });
}
