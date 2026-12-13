import 'dart:io';

import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'analyzer_summary.dart' show runSingleRequest;
import 'private_home.dart' show withPrivateHome;
import 'project_layout.dart' show LayoutManifest, layOutProject;

/// `analyzer: exclude:` in the summary mode of the `dart_analyze` aspect, held
/// against the SDK's own `dart analyze` over the same staged project.
///
/// The two read excludes with different copies of `package:analyzer`, which
/// disagree on a pattern that arrives through an `include:`: the SDK's takes
/// it relative to the options file that includes it, the pinned package
/// relative to the file that declares it. Every case here has the SDK's
/// `dart analyze` as its reference, so an SDK that changes its mind fails it.
void main(List<String> args) {
  final String dart = Runfiles.create().rlocation(args.single);
  final String sdk = File(Platform.resolvedExecutable).parent.parent.path;
  late Directory tmp;
  late String sdkSummary;

  setUpAll(() async {
    tmp = Directory(
      Directory.systemTemp
          .createTempSync('excludes_test_')
          .resolveSymbolicLinksSync(),
    );
    sdkSummary = p.join(tmp.path, 'sdk.sum');
    final err = StringBuffer();
    final int code = await runSingleRequest(
      ['sdk', '--sdk', sdk, '--out', sdkSummary],
      outSink: StringBuffer(),
      errSink: err,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );
    expect(code, 0, reason: '$err');
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  /// Checks that of the files of [own], each with the one lint, exactly those
  /// in [reported] are reported, by `analyzer_summary` and by `dart analyze`.
  ///
  /// [options] are the options files, by workspace path; those named
  /// `analysis_options.yaml` are the listed ones, but for those in [unlisted].
  Future<void> check({
    required Map<String, String> options,
    required List<String> own,
    required List<String> reported,
    Set<String> unlisted = const {},
  }) async {
    final String dir = tmp.createTempSync('case_').path;
    String input(String rel) => p.join(dir, 'in', rel);
    void write(String rel, String text) => File(input(rel))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);

    options.forEach(write);
    for (final rel in own) {
      write(rel, 'undeclared() => 1;\n');
    }
    final manifest =
        '${[
          'name\tt',
          'sdk\t${Platform.version.split(' ').first}',
          'named\t1',
          for (final name in ['a', 'b', 'lints']) 'pkg\t$name\t$name\t3.12\t',
          for (final rel in [...options.keys, ...own]) 'file\t${input(rel)}\t$rel\t\t0',
          for (final rel in own) 'own\t${input(rel)}\t$rel',
          for (final rel in options.keys)
            if (p.basename(rel) == 'analysis_options.yaml' && !unlisted.contains(rel)) 'options\t${input(rel)}\t$rel',
        ].join('\n')}\n';
    write('t.layout', manifest);

    final String stamp = p.join(dir, 'stamp');
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runSingleRequest(
      [
        'analyze',
        '--sdk',
        sdk,
        '--sdk-summary',
        sdkSummary,
        '--layout',
        input('t.layout'),
        '--project',
        p.join(dir, 'summary', 't.proj'),
        '--stamp',
        stamp,
        '--fatal-infos',
        for (final rel in own) ...['--source', 'src/$rel'],
      ],
      outSink: out,
      errSink: err,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );

    final String project = p.join(dir, 'stock', 't.proj');
    layOutProject(LayoutManifest.parse(manifest), project);
    final ProcessResult stock = withPrivateHome(
      'excludes_test_home.',
      (env) => Process.runSync(dart, [
        'analyze',
        '--fatal-infos',
        project,
      ], environment: env),
    );

    List<String> reportedIn(String output) => [
      for (final rel in own)
        if (p.posix.joinAll(p.split(output)).contains('$rel:1:1 - ')) rel,
    ];
    final stockText = '${stock.stdout}${stock.stderr}';
    expect(reportedIn(stockText), reported, reason: 'dart analyze: $stockText');
    expect(stock.exitCode, reported.isEmpty ? 0 : 1, reason: stockText);
    expect(reportedIn('$out'), reported, reason: 'analyzer_summary: $out$err');
    expect(code, reported.isEmpty ? 0 : 1, reason: '$out$err');
    expect(File(stamp).existsSync(), reported.isEmpty);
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
