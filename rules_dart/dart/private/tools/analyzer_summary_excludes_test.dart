import 'dart:io';

import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'analyzer_summary.dart' show runSingleRequest;
import 'private_home.dart' show withPrivateHome;
import 'project_layout.dart' show LayoutManifest, layOutProject;

/// Which files the `dart_analyze` aspect's own analyzer reports on under
/// `analyzer: exclude:`, held against the SDK's `dart analyze` over the
/// workspace the staged project is made from.
///
/// Not over the staged project: there `dart analyze` reads the excludes the
/// staging writes as well, and a file they hide is hidden from both. An SDK
/// that changes the rule (see `analyzed_files.dart`) fails these tests.
void main(List<String> args) {
  final String dart = Runfiles.create().rlocation(args.single);
  final String sdk = File(Platform.resolvedExecutable).parent.parent.path;
  late Directory tmp;
  late String sdkSummary;
  late String depSummary;

  Future<({int code, String text})> run(List<String> args) async {
    final out = StringBuffer();
    final int code = await runSingleRequest(
      args,
      outSink: out,
      errSink: out,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );
    return (code: code, text: '$out');
  }

  ProcessResult dartAnalyze(String directory) => withPrivateHome(
    'excludes_test_home.',
    (env) => Process.runSync(
      dart,
      ['analyze', '--fatal-infos', '.'],
      workingDirectory: directory,
      environment: env,
    ),
  );

  setUpAll(() async {
    tmp = Directory(
      Directory.systemTemp
          .createTempSync('excludes_test_')
          .resolveSymbolicLinksSync(),
    );
    sdkSummary = p.join(tmp.path, 'sdk.sum');
    final ({int code, String text}) sdkRun = await run([
      'sdk',
      '--sdk',
      sdk,
      '--out',
      sdkSummary,
    ]);
    expect(sdkRun.code, 0, reason: sdkRun.text);

    depSummary = p.join(tmp.path, 'dep.sum');
    final String dep = p.join(tmp.path, 'dep', 'lib', 'dep.dart');
    _write(dep, 'int dep() => 1;\n');
    final String packages = p.join(tmp.path, 'dep', 'package_config.json');
    _write(
      packages,
      '{"configVersion": 2, "packages": [{"name": "dep", "rootUri": "./", '
      '"packageUri": "lib/", "languageVersion": "3.12"}]}',
    );
    final ({int code, String text}) depRun = await run([
      'summarize',
      '--sdk',
      sdk,
      '--sdk-summary',
      sdkSummary,
      '--packages',
      packages,
      '--source',
      dep,
      '--uri',
      'package:dep/dep.dart',
      '--out',
      depSummary,
    ]);
    expect(depRun.code, 0, reason: depRun.text);
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  /// Checks that of the target's files [own], which all break a lint, exactly
  /// [reported] are reported: by `dart analyze` in the workspace, and the same
  /// diagnostics by `analyzer_summary`, without and with the summary of a
  /// dependency.
  ///
  /// [options] are the options files, by workspace path; those named
  /// `analysis_options.yaml` are the listed ones, but for those in [unlisted].
  /// [texts] are the files of [own] that hold something else before the lint.
  /// [others] are files of the workspace that belong to another target.
  /// [generated] are directories a rule writes, with their files: staged, but
  /// not in the workspace.
  Future<void> check({
    required Map<String, String> options,
    required List<String> own,
    required List<String> reported,
    Set<String> unlisted = const {},
    Map<String, String> texts = const {},
    Map<String, String> others = const {},
    Map<String, List<String>> generated = const {},
  }) async {
    const lint = 'undeclared() => 1;\n';
    final String dir = tmp.createTempSync('case_').path;
    String input(String rel) => p.join(dir, 'in', rel);
    final workspace = <String, String>{
      ...options,
      ...others,
      for (final (i, rel) in own.indexed)
        rel: '${texts[rel] ?? ''}${lint.replaceFirst('(', '$i(')}',
    };
    workspace.forEach((rel, text) => _write(input(rel), text));
    const packages = ['a', 'b', 'lints'];
    _write(
      input('.dart_tool/package_config.json'),
      '{"configVersion": 2, "packages": [${[for (final name in packages) '{"name": "$name", "rootUri": "../$name", "packageUri": "lib/", "languageVersion": "3.12"}'].join(', ')}]}',
    );
    String output(String directory) => p.join(dir, 'out', directory);
    generated.forEach((directory, files) {
      for (final name in files) {
        _write(p.join(output(directory), name), lint);
      }
    });

    final ProcessResult stock = dartAnalyze(input(''));
    // A file of another target is that target's to report.
    final String expected = [
      for (final String line in '${stock.stdout}${stock.stderr}'.split('\n'))
        if (_files(line).every(own.contains)) line,
    ].join('\n');
    expect(_files(expected), reported, reason: 'dart analyze: $expected');
    if (others.isEmpty) {
      expect(stock.exitCode, reported.isEmpty ? 0 : isNot(0), reason: expected);
    }

    final String manifest = [
      'name\tt',
      'sdk\t${Platform.version.split(' ').first}',
      'named\t1',
      for (final name in [...packages, 'dep']) 'pkg\t$name\t$name\t3.12\t',
      for (final rel in workspace.keys) 'file\t${input(rel)}\t$rel\t\t0',
      for (final rel in generated.keys) 'file\t${output(rel)}\t$rel\t\t1',
      for (final rel in own) 'own\t${input(rel)}\t$rel',
      for (final rel in options.keys)
        if (p.basename(rel) == 'analysis_options.yaml' &&
            !unlisted.contains(rel))
          'options\t${input(rel)}\t$rel',
      '',
    ].join('\n');
    final String layout = p.join(dir, 't.layout');
    _write(layout, manifest);
    for (final summaries in [
      <String>[],
      ['--summary', depSummary],
    ]) {
      final String stamp = p.join(dir, 'stamp${summaries.length}');
      final ({int code, String text}) got = await run([
        'analyze',
        '--sdk',
        sdk,
        '--sdk-summary',
        sdkSummary,
        ...summaries,
        '--layout',
        layout,
        '--project',
        p.join(dir, 'stage', 't.proj'),
        '--stamp',
        stamp,
        '--fatal-infos',
        for (final rel in own) ...['--source', 'src/$rel'],
      ]);
      final reason = 'analyzer_summary $summaries: ${got.text}';
      expect(_diagnostics(got.text), _diagnostics(expected), reason: reason);
      expect(got.code, reported.isEmpty ? 0 : 1, reason: reason);
      expect(File(stamp).existsSync(), reported.isEmpty);
    }

    // What the targets that cannot use `analyzer_summary` run.
    if (generated.isNotEmpty) {
      final String project = p.join(dir, 'fallback', 't.proj');
      layOutProject(LayoutManifest.parse(manifest), project);
      final ProcessResult staged = dartAnalyze(project);
      expect(
        [
          for (final String file in _files('${staged.stdout}'))
            p.posix.relative(file, from: 'src'),
        ],
        reported,
        reason: 'dart analyze, staged: ${staged.stdout}${staged.stderr}',
      );
    }
  }

  const rule = 'linter:\n  rules:\n    - always_declare_return_types\n';
  String excluding(String pattern) =>
      'analyzer:\n  exclude:\n    - "$pattern"\n$rule';

  test('written in the options file that governs', () async {
    await check(
      options: {'analysis_options.yaml': excluding('**/*.g.dart')},
      own: ['a/lib/a.g.dart', 'a/lib/b.dart'],
      reported: ['a/lib/b.dart'],
    );
  });

  test('included from a package', () async {
    await check(
      options: {
        'analysis_options.yaml': 'include: package:lints/shared.yaml\n',
        'lints/lib/shared.yaml': excluding('**/*.g.dart'),
      },
      own: ['a/lib/a.g.dart', 'a/lib/b.dart'],
      reported: ['a/lib/b.dart'],
    );
  });

  test('included through a second file', () async {
    await check(
      options: {
        'analysis_options.yaml': 'include: package:lints/outer.yaml\n',
        'lints/lib/outer.yaml': 'include: src/inner.yaml\n',
        'lints/lib/src/inner.yaml': excluding('a/lib/gen/**'),
      },
      own: [
        'a/lib/b.dart',
        'a/lib/gen/c.dart',
        'lints/lib/src/a/lib/gen/d.dart',
      ],
      reported: ['a/lib/b.dart', 'lints/lib/src/a/lib/gen/d.dart'],
    );
  });

  test('an included pattern starts at the including file', () async {
    await check(
      options: {
        'a/analysis_options.yaml': 'include: ../shared.yaml\n',
        'shared.yaml': excluding('lib/gen/**'),
      },
      own: ['a/lib/b.dart', 'a/lib/gen/c.dart'],
      reported: ['a/lib/b.dart'],
    );
  });

  test('an included pattern does not start at the declaring file', () async {
    await check(
      options: {
        'a/analysis_options.yaml': 'include: ../shared.yaml\n',
        'shared.yaml': excluding('a/lib/gen/**'),
      },
      own: ['a/lib/b.dart', 'a/lib/gen/c.dart'],
      reported: ['a/lib/b.dart', 'a/lib/gen/c.dart'],
    );
  });

  // `b/lib/gen` matches the pattern of `a`'s options from where it is
  // declared. It is neither excluded, nor left to the options of `b`, which
  // do not have the rule.
  test('an included pattern leaves a sibling and its options alone', () async {
    await check(
      options: {
        'a/analysis_options.yaml': 'include: ../shared.yaml\n',
        'b/analysis_options.yaml': 'linter:\n  rules:\n    - avoid_print\n',
        'b/lib/gen/analysis_options.yaml': rule,
        'shared.yaml': excluding('**/gen/**'),
      },
      own: ['a/lib/gen/c.dart', 'b/lib/b.dart', 'b/lib/gen/d.dart'],
      reported: ['b/lib/gen/d.dart'],
    );
  });

  // As above, with options files that are not analyzed themselves.
  test('an unlisted options file governs a sibling directory', () async {
    await check(
      options: {
        'a/analysis_options.yaml': 'include: package:lints/shared.yaml\n',
        'lints/lib/gen/analysis_options.yaml': rule,
        'lints/lib/shared.yaml': excluding('**/gen/**'),
      },
      unlisted: {'lints/lib/gen/analysis_options.yaml'},
      own: ['lints/lib/gen/sub/x.dart'],
      reported: ['lints/lib/gen/sub/x.dart'],
    );
  });

  test('an excluded options file governs a sibling directory', () async {
    await check(
      options: {
        'analysis_options.yaml': 'analyzer:\n  exclude:\n    - "**/*.yaml"\n',
        'a/analysis_options.yaml': 'include: package:b/shared.yaml\n',
        'b/lib/gen/analysis_options.yaml': rule,
        'b/lib/shared.yaml': excluding('**/gen/**'),
      },
      own: ['b/lib/gen/y.dart'],
      reported: ['b/lib/gen/y.dart'],
    );
  });

  // The analyzer does not look into a directory a pattern matches.
  for (final pattern in ['a/lib/gen', '**/gen', 'a/lib/*']) {
    for (final included in [false, true]) {
      final how = included ? 'included' : 'direct';
      test('$how, matching a directory: $pattern', () async {
        await check(
          options: {
            'analysis_options.yaml': included
                ? 'include: package:lints/shared.yaml\n'
                : excluding(pattern),
            if (included) 'lints/lib/shared.yaml': excluding(pattern),
            'a/lib/gen/analysis_options.yaml': rule,
          },
          own: ['a/bin/b.dart', 'a/lib/gen/c.dart', 'a/lib/gen/sub/d.dart'],
          reported: ['a/bin/b.dart'],
        );
      });
    }
  }

  // `.` and `**` written at the root of the workspace, which is `src` here.
  for (final (pattern, reported) in [
    ('.', ['a/lib/b.dart']),
    ('**', <String>[]),
    ('*', <String>[]),
  ]) {
    test('at the root: $pattern', () async {
      await check(
        options: {'analysis_options.yaml': excluding(pattern)},
        own: ['a/lib/b.dart'],
        reported: reported,
      );
    });
  }

  // Before Dart 3.14 a `**/` stands for one directory at least.
  final List<int> version = [
    for (final part in Platform.version.split('.').take(2)) int.parse(part),
  ];
  final bool zeroDirectories = version[0] > 3 || version[1] >= 14;
  for (final pattern in ['**/*.g.dart', '{**/a,**/b}.g.dart']) {
    test('a file beside the options file: $pattern', () async {
      await check(
        options: {'a/lib/analysis_options.yaml': excluding(pattern)},
        own: ['a/lib/a.g.dart', 'a/lib/src/b.g.dart'],
        reported: [if (!zeroDirectories) 'a/lib/a.g.dart'],
      );
    });
  }

  // A library is analyzed as a whole, so what is in a directory the analyzer
  // does not look into is still reached from outside. Only a pattern that
  // matches the file itself keeps it quiet: errors, warnings and lints alike.
  group('a library with parts in two directories', () {
    const broken = "int e() => '';\nvoid w() {\n  var u = 1;\n}\n";
    const _Files part = (
      own: ['a/lib/a.dart', 'a/lib/gen/a.g.dart'],
      texts: {
        'a/lib/a.dart': "part 'gen/a.g.dart';\n",
        'a/lib/gen/a.g.dart': "part of '../a.dart';\n$broken",
      },
    );
    const _Files library = (
      own: ['a/lib/gen/a.dart', 'a/lib/p.dart'],
      texts: {
        'a/lib/gen/a.dart': "part '../p.dart';\n$broken",
        'a/lib/p.dart': "part of 'gen/a.dart';\n",
      },
    );
    const _Files named = (
      own: ['a/lib/a.dart', 'a/lib/gen/a.g.dart'],
      texts: {
        'a/lib/a.dart': "library named;\npart 'gen/a.g.dart';\n",
        'a/lib/gen/a.g.dart': 'part of named;\n$broken',
      },
    );
    const _Files nested = (
      own: ['a/lib/a.dart', 'a/lib/gen/m.dart', 'a/lib/gen/sub/n.dart'],
      texts: {
        'a/lib/a.dart': "part 'gen/m.dart';\n",
        'a/lib/gen/m.dart': "part of '../a.dart';\npart 'sub/n.dart';\n",
        'a/lib/gen/sub/n.dart': "part of '../m.dart';\n$broken",
      },
    );
    for (final (String name, _Files files, Map<String, List<String>> reportedBy)
        in [
          (
            'a part',
            part,
            {
              '**/gen': part.own,
              '**/gen/**': ['a/lib/a.dart'],
              '**/*.g.dart': ['a/lib/a.dart'],
              'a/lib/*.dart': ['a/lib/gen/a.g.dart'],
              'a/lib': <String>[],
            },
          ),
          (
            'the library',
            library,
            {
              '**/gen': library.own,
              '**/gen/**': ['a/lib/p.dart'],
              'a/lib/*.dart': ['a/lib/gen/a.dart'],
            },
          ),
          (
            'a part by name',
            named,
            {
              '**/gen': named.own,
              '**/gen/**': ['a/lib/a.dart'],
            },
          ),
          (
            'a part of a part',
            nested,
            {
              '**/gen': nested.own,
              '**/sub': nested.own,
              '**/gen/**': ['a/lib/a.dart'],
              '**/sub/**': ['a/lib/a.dart', 'a/lib/gen/m.dart'],
              '**/m.dart': ['a/lib/a.dart', 'a/lib/gen/sub/n.dart'],
            },
          ),
        ]) {
      reportedBy.forEach((pattern, reported) {
        test('$name, $pattern', () async {
          await check(
            options: {'analysis_options.yaml': excluding(pattern)},
            own: files.own,
            texts: files.texts,
            reported: reported,
          );
        });
      });
    }

    // The options file is not read either, so neither its exclude nor its
    // `ignore` applies.
    test('a part whose library is of another target', () async {
      await check(
        options: {'analysis_options.yaml': excluding('**/gen')},
        own: ['a/lib/gen/a.g.dart'],
        texts: part.texts,
        others: {'a/lib/a.dart': part.texts['a/lib/a.dart']!},
        reported: ['a/lib/gen/a.g.dart'],
      );
    });

    // `lib/m.dart` names a library that a package URI cannot reach, so it is
    // analyzed as one itself, with its part.
    test('a part of a part that has no library', () async {
      await check(
        options: {'analysis_options.yaml': excluding('**/gen')},
        own: ['a/lib/gen/n.dart'],
        texts: {'a/lib/gen/n.dart': "part of '../m.dart';\n"},
        others: {
          'a/bin/a.dart': "part '../lib/m.dart';\n",
          'a/lib/m.dart': "part of '../bin/a.dart';\npart 'gen/n.dart';\n",
        },
        reported: ['a/lib/gen/n.dart'],
      );
    });

    // Nothing that is analyzed leads to the library.
    test('a library that its part only names', () async {
      await check(
        options: {'analysis_options.yaml': excluding('**/gen')},
        own: ['a/lib/gen/a.dart', 'a/lib/p.dart'],
        texts: {
          'a/lib/gen/a.dart': "library named;\npart '../p.dart';\n",
          'a/lib/p.dart': 'part of named;\n',
        },
        reported: ['a/lib/p.dart'],
      );
    });

    test('an options file in a directory not looked into', () async {
      await check(
        options: {
          'analysis_options.yaml': excluding('**/gen'),
          'a/lib/gen/analysis_options.yaml':
              'analyzer:\n  errors:\n    return_of_invalid_type: ignore\n'
              '  exclude:\n    - "*.g.dart"\n',
        },
        own: part.own,
        texts: part.texts,
        reported: part.own,
      );
    });

    test('a part that the library lists but does not have', () async {
      await check(
        options: {'analysis_options.yaml': excluding('**/gen')},
        own: part.own,
        texts: {...part.texts, 'a/lib/a.dart': ''},
        reported: ['a/lib/a.dart'],
      );
    });

    test('a part in a hidden directory', () async {
      await check(
        options: {'analysis_options.yaml': rule},
        own: ['a/lib/.gen/a.g.dart', 'a/lib/a.dart'],
        texts: {
          'a/lib/.gen/a.g.dart': part.texts['a/lib/gen/a.g.dart']!,
          'a/lib/a.dart': "part '.gen/a.g.dart';\n",
        },
        reported: ['a/lib/a.dart'],
      );
    });
  });

  // `a/lib/gen` is staged from two inputs: the target's own file, and a
  // directory a rule writes.
  for (final (pattern, reported) in [
    ('none', ['a/lib/gen/hand.dart', 'a/lib/gen/sub/hand.dart']),
    ('**/sub', ['a/lib/gen/hand.dart']),
    ('**/gen', <String>[]),
  ]) {
    test('beside a generated directory: $pattern', () async {
      await check(
        options: {'analysis_options.yaml': excluding(pattern)},
        own: ['a/lib/gen/hand.dart', 'a/lib/gen/sub/hand.dart'],
        generated: {
          'a/lib/gen': ['x.dart', 'sub/y.dart'],
          'b/lib': ['z.dart'],
        },
        reported: reported,
      );
    });
  }

  test('every file of a target, by its directory', () async {
    await check(
      options: {'analysis_options.yaml': excluding('a/lib')},
      own: ['a/lib/gen/c.dart'],
      reported: [],
    );
  });

  test('every file of a target', () async {
    await check(
      options: {
        'analysis_options.yaml': 'include: package:lints/shared.yaml\n',
        'lints/lib/shared.yaml': excluding('**/*.g.dart'),
      },
      own: ['a/lib/a.g.dart'],
      reported: [],
    );
  });
}

/// Files of a target, and what some of them hold.
typedef _Files = ({List<String> own, Map<String, String> texts});

void _write(String path, String text) => File(path)
  ..parent.createSync(recursive: true)
  ..writeAsStringSync(text);

/// The `path:line:column code` of each diagnostic printed in [output].
Set<String> _diagnostics(String output) => {
  for (final match in _diagnostic.allMatches(output))
    '${match[1]!.replaceAll(r'\', '/')}${match[2]} ${match[3]}',
};

/// The Dart files the diagnostics printed in [output] are in, sorted.
List<String> _files(String output) =>
    {for (final String d in _diagnostics(output)) d.split(':').first}.toList()
      ..sort();

final _diagnostic = RegExp(
  r'^ *(?:error|warning|info) - (.*?\.dart)(:\d+:\d+) - .* - (\w+)\s*$',
  multiLine: true,
);
