import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'analysis_baseline.dart'
    show
        AnalysisBaseline,
        BaselineDiagnostic,
        BaselineException,
        BaselineGroup,
        BaselineReport,
        baselineFailureLine;
import 'analyze_runner.dart' as analyze_runner;
import 'analyze_runner_machine.dart' show maxDiagnosticRank;
import 'analyze_runner_test_support.dart'
    show defineRunnerSubprocessBaselineTests;

/// The `analyze_runner`'s staged-source check refuses directives that would
/// read undeclared host files before `dart analyze` runs.
///
/// The runner is driven as a subprocess (it exits rather than returning), so
/// this test takes the built runner's runfiles path as its argument. The
/// refusal lands before any `dart` invocation, so `--dart` never runs.
void main(List<String> args) {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('analyze_runner_test_');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test(
    'refuses a triple-quoted import before analyzing',
    skip: args.isEmpty ? 'no analyze_runner runfiles path in args[0]' : null,
    () {
      // A multi-line first line the guard keeps but the front end drops would
      // read an undeclared host file through the analyzer's working directory.
      final String runner = Runfiles.create().rlocation(args[0]);
      final project = Directory('${tmp.path}/demo.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/pkg').createSync(recursive: true);
      File('${project.path}/src/pkg/main.dart').writeAsStringSync(
        "import '''   \n/secret/s.dart''';\n"
        'void main() => print(hostSecret);\n',
      );
      File('${project.path}/src/pkg/ok.dart')
          .writeAsStringSync('const ok = 1;\n');
      final stamp = File('${tmp.path}/analyzed.txt');
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        runner,
        '--dart',
        'never-reached-dart',
        '--project',
        project.path,
        '--stamp',
        stamp.path,
        '--source',
        'src/pkg/main.dart',
      ]);
      expect(res.exitCode, isNonZero);
      expect(
        res.stderr as String,
        contains("import '   \n/secret/s.dart' is not a declared input"),
      );
      expect(stamp.existsSync(), isFalse);
    },
  );

  _definePruneTests(() => tmp);
  _defineStrippedCopyTests(args, () => tmp);
  _defineRunnerVerdictUnitTests();
  _defineRunnerFatalSeverityTests(args, () => tmp);
  defineRunnerSubprocessBaselineTests(args, () => tmp);
}

void _definePruneTests(Directory Function() currentTmp) {
  group('pruneOrphanedStagedFiles', () {
    Directory stageSrc(String name) {
      final project = Directory('${currentTmp().path}/$name.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/pkg').createSync(recursive: true);
      Directory('${project.path}/.dart_tool').createSync(recursive: true);
      return project;
    }

    void writeSrcManifest(Directory project, List<String> lines) {
      File('${project.path}/.dart_tool/src_manifest.txt')
          .writeAsStringSync("${lines.join('\n')}\n");
    }

    test('keys the allow-list src-relative and deletes unlisted files', () {
      final Directory project = stageSrc('demo');
      File('${project.path}/src/pkg/keep.dart')
          .writeAsStringSync('const keep = 1;\n');
      File('${project.path}/src/pkg/drop.dart')
          .writeAsStringSync('const drop = 1;\n');
      writeSrcManifest(project, ['pkg/keep.dart']);

      final Set<String>? allowed = analyze_runner.pruneOrphanedStagedFiles(
        project.path,
      );

      expect(allowed, {'pkg/keep.dart'});
      expect(File('${project.path}/src/pkg/keep.dart').existsSync(), isTrue);
      expect(File('${project.path}/src/pkg/drop.dart').existsSync(), isFalse);
    });

    test('a dot-slashed manifest line names the same staged file', () {
      final Directory project = stageSrc('dotslash');
      File('${project.path}/src/pkg/keep.dart')
          .writeAsStringSync('const keep = 1;\n');
      writeSrcManifest(project, ['./pkg/keep.dart']);

      final Set<String>? allowed = analyze_runner.pruneOrphanedStagedFiles(
        project.path,
      );

      expect(allowed, {'pkg/keep.dart'});
      expect(File('${project.path}/src/pkg/keep.dart').existsSync(), isTrue);
    });

    test('without a manifest nothing is pruned', () {
      final Directory project = stageSrc('bare');
      File('${project.path}/src/pkg/any.dart')
          .writeAsStringSync('const any = 1;\n');

      expect(analyze_runner.pruneOrphanedStagedFiles(project.path), isNull);
      expect(File('${project.path}/src/pkg/any.dart').existsSync(), isTrue);
    });
  });
}

void _defineRunnerVerdictUnitTests() {
  group('machine parsing and baseline verdict', () {
    _defineRunnerEscapeParseTest();
    _defineRunnerCeilingTests();
    _defineRunnerWindowsPathAndFooterTests();
  });
}

void _defineRunnerEscapeParseTest() {
  test('parses escaped pipes and Windows paths and rejects corrupt lines', () {
    const winProject = r'C:\work\demo.proj\';
    const machineOut =
        r'INFO|LINT|AVOID_PRINT|C:\\work\\demo.proj\\src\\lib\\a.dart|4|3|5|'
        r'Use a \| b in C:\\work\\demo.proj\\src\\lib\\a.dart'
        '\n';
    final List<BaselineDiagnostic> parsed = analyze_runner
        .parseMachineDiagnostics(machineOut, winProject)!;
    expect(parsed, hasLength(1));
    expect(parsed.single.path, 'lib/a.dart');
    expect(parsed.single.code, 'avoid_print');
    expect(parsed.single.text, contains(r'Use a | b in lib\a.dart'));

    expect(
      analyze_runner.parseMachineDiagnostics('not-a-machine-line\n', '/proj'),
      isNull,
    );
    expect(
      analyze_runner.parseMachineDiagnostics(
        'INFO|LINT|X|f|1|2|3|dangling\\',
        '/proj',
      ),
      isNull,
    );
  });
}

void _defineRunnerCeilingTests() {
  test('judges machine diagnostics against per-file ceilings', () {
    const project = '/work/stage.proj';
    String line(String level, String code, String file, int row) =>
        '$level|LINT|$code|$project/src/$file|$row|1|4|msg\n';

    final baseline = AnalysisBaseline.parse(
      '{"lib/a.dart":{"avoid_print":2,"undefined_identifier":1}}',
      source: 'runner_baseline.json',
    );

    final atCeiling = BaselineReport.of(
      analyze_runner.parseMachineDiagnostics(
        line('INFO', 'AVOID_PRINT', 'lib/a.dart', 1) +
            line('INFO', 'AVOID_PRINT', 'lib/a.dart', 2) +
            line('ERROR', 'UNDEFINED_IDENTIFIER', 'lib/a.dart', 3),
        project,
      )!,
      baseline,
    );
    expect(atCeiling.passes, isTrue);
    final BaselineGroup atCeilingGroup = atCeiling.groupFor(
      'lib/a.dart',
      'avoid_print',
    )!;
    expect(atCeilingGroup.path, 'lib/a.dart');
    expect(atCeilingGroup.code, 'avoid_print');
    expect(atCeilingGroup.observed, 2);
    expect(atCeilingGroup.ceiling, 2);
    expect(atCeilingGroup.withinCeiling, isTrue);

    final overCeiling = BaselineReport.of(
      analyze_runner.parseMachineDiagnostics(
        line('INFO', 'AVOID_PRINT', 'lib/a.dart', 1) * 3,
        project,
      )!,
      baseline,
    );
    expect(overCeiling.passes, isFalse);
    final BaselineGroup overCeilingGroup = overCeiling.groupFor(
      'lib/a.dart',
      'avoid_print',
    )!;
    expect(overCeilingGroup.path, 'lib/a.dart');
    expect(overCeilingGroup.code, 'avoid_print');
    expect(overCeilingGroup.observed, 3);
    expect(overCeilingGroup.ceiling, 2);
    expect(overCeilingGroup.withinCeiling, isFalse);
    expect(
      baselineFailureLine(overCeilingGroup),
      contains('observed 3, ceiling 2'),
    );

    final List<String> unkeyedAndOtherFile = [
      line('INFO', 'UNUSED_IMPORT', 'lib/a.dart', 1),
      line('INFO', 'AVOID_PRINT', 'lib/other.dart', 1),
      line('ERROR', 'URI_DOES_NOT_EXIST', 'lib/a.dart', 2),
    ];
    for (final raw in unkeyedAndOtherFile) {
      final report = BaselineReport.of(
        analyze_runner.parseMachineDiagnostics(raw, project)!,
        baseline,
      );
      expect(report.passes, isFalse, reason: raw);
    }
  });

  test('rejects invalid JSON, negative counts, and non-normalized paths', () {
    expect(
      AnalysisBaseline.parse('{"pkg/x.dart":{"dead_code":-0}}')
          .ceilingFor('pkg/x.dart', 'dead_code'),
      0,
    );
    for (final (badJson, offending) in [
      ('{"pkg/x.dart":', 'pkg/x.dart'),
      ('{"pkg/x.dart":{"dead_code":-2}}', 'dead_code'),
      ('{"/abs/x.dart":{"dead_code":1}}', '/abs/x.dart'),
      ('{"./pkg/x.dart":{"dead_code":1}}', './pkg/x.dart'),
      ('{"pkg//x.dart":{"dead_code":1}}', 'pkg//x.dart'),
    ]) {
      expect(
        () => AnalysisBaseline.parse(badJson, source: 'runner_baseline.json'),
        throwsA(
          isA<BaselineException>().having(
            (e) => e.message,
            'message',
            allOf(contains('runner_baseline.json'), contains(offending)),
          ),
        ),
      );
    }
  });
}

/// Stages a `<name>.proj` tree whose `src/analysis_options.yaml` is a symlink
/// into a read-only file enabling a project lint rule.
({Directory project, File target}) _stageKeyedProject(
  Directory base,
  String name,
) {
  final project = Directory('${base.path}/$name.proj')
    ..createSync(recursive: true);
  Directory('${project.path}/src/lib').createSync(recursive: true);
  Directory('${project.path}/.dart_tool').createSync(recursive: true);
  File('${project.path}/pubspec.yaml')
      .writeAsStringSync('name: demo\nenvironment:\n  sdk: "^3.0.0"\n');
  File('${project.path}/.dart_tool/package_config.json').writeAsStringSync(
    '{"configVersion": 2, "packages": '
    '[{"name": "demo", "rootUri": "../src", "packageUri": "lib/", "languageVersion": "3.0"}]}',
  );
  File('${project.path}/src/lib/a.dart').writeAsStringSync('int a() => 1;\n');
  File('${project.path}/src/lib/b.dart').writeAsStringSync('int b() => 2;\n');
  File('${project.path}/.dart_tool/src_manifest.txt')
      .writeAsStringSync('lib/a.dart\nlib/b.dart\nanalysis_options.yaml\n');
  final target = File('${base.path}/$name.options.yaml')
    ..writeAsStringSync(
      'linter:\n  rules:\n    no_stdout_in_worker: true\n    avoid_print: true\n',
    );
  Link('${project.path}/src/analysis_options.yaml').createSync(target.path);
  return (project: project, target: target);
}

void _defineStrippedCopyTests(
  List<String> args,
  Directory Function() currentTmp,
) {
  group('stageStrippedProjectCopy', () {
    test('copies and strips keyed options without touching the target', () {
      final ({Directory project, File target}) keyed = _stageKeyedProject(
        currentTmp(),
        'keyed',
      );
      final Set<String>? allowed = analyze_runner.pruneOrphanedStagedFiles(
        keyed.project.path,
      );

      final String? scratch = analyze_runner.stageStrippedProjectCopy(
        keyed.project.path,
        allowed,
      );

      expect(scratch, isNotNull);
      final stripped = File('$scratch/src/analysis_options.yaml');
      expect(
        stripped.readAsStringSync(),
        isNot(contains('no_stdout_in_worker')),
      );
      expect(stripped.readAsStringSync(), contains('avoid_print'));
      expect(
        keyed.target.readAsStringSync(),
        contains('no_stdout_in_worker: true'),
      );
      expect(File('$scratch/src/lib/a.dart').existsSync(), isTrue);
      Directory(scratch!).deleteSync(recursive: true);
    });

    test('returns null when no project lint keys are enabled', () {
      final project = Directory('${currentTmp().path}/plain.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src').createSync(recursive: true);
      File('${project.path}/src/analysis_options.yaml')
          .writeAsStringSync('linter:\n  rules:\n    avoid_print: true\n');

      expect(
        analyze_runner.stageStrippedProjectCopy(project.path, null),
        isNull,
      );
    });
  });

  _defineStrippedSubprocessTest(args, currentTmp);
}

void _defineStrippedSubprocessTest(
  List<String> args,
  Directory Function() currentTmp,
) {
  test(
    'analyze_runner subprocess strips project lint keys and cleans scratch',
    skip: args.length < 2
        ? 'needs analyze_runner and dart runfiles paths'
        : null,
    () {
      final rf = Runfiles.create();
      final String runner = rf.rlocation(args[0]);
      final String dartBin = rf.rlocation(args[1]);
      final ({Directory project, File target}) keyed = _stageKeyedProject(
        currentTmp(),
        'subproc_keyed',
      );
      final stamp = File('${currentTmp().path}/subproc_keyed.analyzed');
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        runner,
        '--dart',
        dartBin,
        '--project',
        keyed.project.path,
        '--stamp',
        stamp.path,
        '--fatal-infos',
      ]);
      expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
      expect(stamp.existsSync(), isTrue);
      expect(res.stdout as String, isNot(contains('undefined_lint')));
      expect(
        keyed.target.readAsStringSync(),
        contains('no_stdout_in_worker: true'),
      );
      expect(Directory('${keyed.project.path}.stripped').existsSync(), isFalse);
    },
  );
}

void _defineRunnerFatalSeverityTests(
  List<String> args,
  Directory Function() currentTmp,
) {
  group('analyze_runner fatal_infos and fatal_warnings', () {
    test('maxDiagnosticRank respects fatalInfos and fatalWarnings', () {
      const info = BaselineDiagnostic(
        path: 'lib/a.dart',
        code: 'avoid_print',
        level: 'info',
        text: 'info',
      );
      const warning = BaselineDiagnostic(
        path: 'lib/a.dart',
        code: 'dead_code',
        level: 'warning',
        text: 'warning',
      );
      const error = BaselineDiagnostic(
        path: 'lib/a.dart',
        code: 'undefined_identifier',
        level: 'error',
        text: 'error',
      );
      expect(maxDiagnosticRank([info], fatalInfos: false), 0);
      expect(maxDiagnosticRank([info], fatalInfos: true), 1);
      expect(
        maxDiagnosticRank(
          [warning, info],
          fatalInfos: false,
          fatalWarnings: false,
        ),
        0,
      );
      expect(maxDiagnosticRank([warning, info], fatalInfos: false), 2);
      expect(
        maxDiagnosticRank(
          [error, warning, info],
          fatalInfos: false,
          fatalWarnings: false,
        ),
        3,
      );
    });

    test(
      'handles --no-fatal-infos, --no-fatal-warnings, overrides, reports, and baseline',
      skip: args.length < 2
          ? 'needs analyze_runner and dart runfiles paths'
          : null,
      () {
        final rf = Runfiles.create();
        final String runner = rf.rlocation(args[0]);
        final String dartBin = rf.rlocation(args[1]);
        final Directory base = currentTmp();
        final project = Directory('${base.path}/sev.proj')
          ..createSync(recursive: true);
        Directory('${project.path}/src/lib').createSync(recursive: true);
        Directory('${project.path}/.dart_tool').createSync(recursive: true);
        File('${project.path}/pubspec.yaml')
            .writeAsStringSync('name: demo\nenvironment:\n  sdk: "^3.11.0"\n');
        File('${project.path}/.dart_tool/package_config.json')
            .writeAsStringSync(
              '{"configVersion": 2, "packages": '
              '[{"name": "demo", "rootUri": "../src", "packageUri": "lib/", "languageVersion": "3.11"}]}',
            );
        final optionsFile = File('${project.path}/src/analysis_options.yaml')
          ..writeAsStringSync('linter:\n  rules:\n    - avoid_print\n');
        final srcFile = File('${project.path}/src/lib/a.dart')
          ..writeAsStringSync('const ok = 1;\n');

        var runId = 0;
        ({int exitCode, String stdout, String stderr, File stamp}) runRunner(
          List<String> extraFlags,
        ) {
          final stamp = File('${base.path}/sev_${runId++}.analyzed');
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
              ...extraFlags,
              '--source',
              'src/lib/a.dart',
            ],
          );
          return (
            exitCode: res.exitCode,
            stdout: res.stdout as String,
            stderr: res.stderr as String,
            stamp: stamp,
          );
        }

        // Clean project: silent stdout and clean stamp.
        final ({int exitCode, String stdout, String stderr, File stamp}) clean =
            runRunner(['--no-fatal-infos']);
        expect(clean.exitCode, 0, reason: '${clean.stdout}\n${clean.stderr}');
        expect(clean.stdout, isEmpty);
        expect(clean.stamp.readAsStringSync(), 'analyzed\n');

        // Info-only: fails with --fatal-infos, passes with --no-fatal-infos and writes report.
        srcFile.writeAsStringSync("void f() {\n  print('hi');\n}\n");
        final ({int exitCode, String stdout, String stderr, File stamp})
        infoFail = runRunner(['--fatal-infos']);
        expect(infoFail.exitCode, isNonZero);
        expect(infoFail.stamp.existsSync(), isFalse);

        final ({int exitCode, String stdout, String stderr, File stamp})
        infoPass = runRunner(['--no-fatal-infos']);
        expect(
          infoPass.exitCode,
          0,
          reason: '${infoPass.stdout}\n${infoPass.stderr}',
        );
        expect(infoPass.stdout, contains('avoid_print'));
        expect(infoPass.stdout, contains('lib/a.dart'));
        expect(infoPass.stamp.readAsStringSync(), startsWith('analyzed\n'));
        expect(infoPass.stamp.readAsStringSync(), contains('lib/a.dart'));
        expect(infoPass.stamp.readAsStringSync(), contains('avoid_print'));

        // Warning + info: fails under --no-fatal-infos, passes under --no-fatal-warnings.
        srcFile.writeAsStringSync(
          "int f() {\n  return 1;\n  print('dead');\n  return 0;\n}\n",
        );
        final ({int exitCode, String stdout, String stderr, File stamp})
        warnFail = runRunner(['--no-fatal-infos']);
        expect(warnFail.exitCode, isNonZero);
        expect(warnFail.stamp.existsSync(), isFalse);

        final ({int exitCode, String stdout, String stderr, File stamp})
        warnPass = runRunner(['--no-fatal-infos', '--no-fatal-warnings']);
        expect(
          warnPass.exitCode,
          0,
          reason: '${warnPass.stdout}\n${warnPass.stderr}',
        );
        expect(warnPass.stdout, contains('dead_code'));
        expect(warnPass.stdout, contains('avoid_print'));
        expect(warnPass.stamp.readAsStringSync(), contains('dead_code'));
        expect(warnPass.stamp.readAsStringSync(), contains('avoid_print'));

        // Compile error always fails even with --no-fatal-infos --no-fatal-warnings.
        srcFile.writeAsStringSync('void f() { unknownSymbol(); }\n');
        final ({int exitCode, String stdout, String stderr, File stamp})
        errFail = runRunner(['--no-fatal-infos', '--no-fatal-warnings']);
        expect(errFail.exitCode, isNonZero);
        expect(errFail.stamp.existsSync(), isFalse);

        // Overridden severity in analysis_options.yaml: promote avoid_print to warning.
        optionsFile.writeAsStringSync(
          'analyzer:\n  errors:\n    avoid_print: warning\nlinter:\n  rules:\n    - avoid_print\n',
        );
        srcFile.writeAsStringSync("void f() {\n  print('hi');\n}\n");
        final ({int exitCode, String stdout, String stderr, File stamp})
        overrideFail = runRunner(['--no-fatal-infos']);
        expect(overrideFail.exitCode, isNonZero);
        final ({int exitCode, String stdout, String stderr, File stamp})
        overridePass = runRunner(['--no-fatal-infos', '--no-fatal-warnings']);
        expect(overridePass.exitCode, 0);
        expect(overridePass.stamp.readAsStringSync(), contains('avoid_print'));

        // Baseline still counts all diagnostics even with --no-fatal-infos --no-fatal-warnings.
        final baselineFile = File('${base.path}/sev_baseline.json')
          ..writeAsStringSync('{"lib/a.dart":{"avoid_print":0}}\n');
        final ({int exitCode, String stdout, String stderr, File stamp})
        baselineFail = runRunner([
          '--no-fatal-infos',
          '--no-fatal-warnings',
          '--baseline',
          baselineFile.path,
        ]);
        expect(baselineFail.exitCode, isNonZero);
        expect(baselineFail.stamp.existsSync(), isFalse);
        expect(baselineFail.stdout, contains('observed 1, ceiling 0'));

        final baselinePassFile = File('${base.path}/sev_baseline_pass.json')
          ..writeAsStringSync('{"lib/a.dart":{"avoid_print":1}}\n');
        final ({int exitCode, String stdout, String stderr, File stamp})
        baselinePass = runRunner([
          '--no-fatal-infos',
          '--no-fatal-warnings',
          '--baseline',
          baselinePassFile.path,
        ]);
        expect(
          baselinePass.exitCode,
          0,
          reason: '${baselinePass.stdout}\n${baselinePass.stderr}',
        );
        expect(baselinePass.stdout, contains('lib/a.dart'));
        expect(baselinePass.stdout, contains('baselined (1/1)'));
        expect(baselinePass.stdout, contains('1 issue found.'));
        final String baselineStamp = baselinePass.stamp.readAsStringSync();
        expect(baselineStamp, startsWith('analyzed\n'));
        expect(baselineStamp, contains('lib/a.dart'));
        expect(baselineStamp, contains('baselined (1/1)'));
        expect(baselineStamp, contains('1 issue found.'));
      },
    );
  });
}

void _defineRunnerWindowsPathAndFooterTests() {
  test('normalizes Windows backslash diagnostic paths to forward slashes', () {
    const winProject = r'C:\work\demo.proj';
    const raw =
        'Analyzing $winProject...\n\n'
        r'   info - src\lib\a.dart:2:3 - Avoid print. - avoid_print'
        '\n'
        r'  error - C:\work\demo.proj\src\lib\b.dart:1:1 - Missing. - parse_error'
        '\n'
        r'  error - sub\analysis_options.yaml:1:1 - Invalid yaml. - parse_error'
        '\n\n'
        '3 issues found.\n';
    final String unstaged = analyze_runner.unstage(raw, winProject);
    expect(
      unstaged,
      contains('   info - lib/a.dart:2:3 - Avoid print. - avoid_print'),
    );
    expect(
      unstaged,
      contains('  error - lib/b.dart:1:1 - Missing. - parse_error'),
    );
    expect(
      unstaged,
      contains(
        '  error - sub/analysis_options.yaml:1:1 - Invalid yaml. - parse_error',
      ),
    );
    expect(unstaged, isNot(contains(r'lib\a.dart')));
    expect(unstaged, isNot(contains(r'lib\b.dart')));
    expect(unstaged, isNot(contains(r'sub\analysis_options.yaml')));
  });

  test('formatBaselineReport matches analyzer_summary footer layout', () {
    final baseline = AnalysisBaseline.parse(
      '{"lib/a.dart":{"avoid_print":1,"dead_code":2}}',
    );
    expect(
      analyze_runner.formatBaselineReport(
        const [],
        BaselineReport.of(const [], baseline),
      ),
      isEmpty,
    );

    const single = [
      BaselineDiagnostic(
        path: 'lib/a.dart',
        code: 'avoid_print',
        level: 'info',
        text: '   info - lib/a.dart:2:3 - msg - avoid_print',
      ),
    ];
    final singleReport = BaselineReport.of(single, baseline);
    expect(
      analyze_runner.formatBaselineReport(single, singleReport),
      '\n'
      '   info - lib/a.dart:2:3 - msg - avoid_print - baselined (1/1)\n'
      '\n'
      '1 issue found.\n',
    );

    const over = [
      BaselineDiagnostic(
        path: 'lib/a.dart',
        code: 'avoid_print',
        level: 'info',
        text: '   info - lib/a.dart:2:3 - msg - avoid_print',
      ),
      BaselineDiagnostic(
        path: 'lib/a.dart',
        code: 'avoid_print',
        level: 'info',
        text: '   info - lib/a.dart:3:3 - msg - avoid_print',
      ),
    ];
    final overReport = BaselineReport.of(over, baseline);
    expect(
      analyze_runner.formatBaselineReport(over, overReport),
      '\n'
      '   info - lib/a.dart:2:3 - msg - avoid_print\n'
      '   info - lib/a.dart:3:3 - msg - avoid_print\n'
      '\n'
      '2 issues found.\n'
      'baseline: lib/a.dart avoid_print: observed 2, ceiling 1\n',
    );
  });
}
