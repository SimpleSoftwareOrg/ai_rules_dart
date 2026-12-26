// What `analyzer_summary` reports of declarations it reads from summaries
// (`summary_offsets.dart`): the same as of the sources they were made from,
// and what happens when the analyzer throws all the same.
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart'
    show AnalysisContextCollection;
import 'package:analyzer/file_system/file_system.dart' as fs;
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/source/source.dart' show Source;
import 'package:analyzer/src/dart/analysis/driver.dart' show AnalysisDriver;
import 'package:analyzer/src/dart/analysis/driver_based_analysis_context.dart'
    show DriverBasedAnalysisContext;
import 'package:analyzer/src/summary/package_bundle_reader.dart'
    show InSummarySource;
import 'package:analyzer/src/summary2/package_bundle_format.dart'
    show PackageBundleReader;
import 'package:path/path.dart' as p;
import 'package:rules_dart_worker/worker_tool_fs.dart';
import 'package:test/test.dart';

import 'analyzer_summary.dart';
import 'summary_offsets.dart';

final Directory _sdkDir = File(Platform.resolvedExecutable).parent.parent;

/// Declarations of package `dep` that are used across packages below.
const String _dep = '''
base class B {}
base mixin M {}
final class F {}
sealed class S extends B {}
sealed class SF extends F {}

class N {
  N(this.value, this._private);
  final String? value;
  final String? _private;
  String? mutable;
  String? get getter => null;
}

class Declaring(final String? value);

extension type Wrapper(String? value) {}

extension Extension on N {
  String? get extended => null;
}
''';

void main() {
  late Directory tmp;
  late String sdkSummary;

  Future<({int code, String printed})> request(
    List<String> args, {
    fs.ResourceProvider? resourceProvider,
  }) async {
    final printed = StringBuffer();
    final int code = await runSingleRequest(
      args,
      outSink: printed,
      errSink: printed,
      resourceProvider: resourceProvider ?? PhysicalResourceProvider.INSTANCE,
    );
    return (code: code, printed: '$printed');
  }

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('summary_offsets').absolute;
    sdkSummary = p.join(tmp.path, 'sdk.sum');
    final ({int code, String printed}) sdk = await request([
      'sdk',
      '--sdk',
      _sdkDir.path,
      '--out',
      sdkSummary,
    ]);
    expect(sdk.code, 0, reason: sdk.printed);
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  /// A new directory.
  Directory fresh() => tmp.createTempSync('case');

  /// Writes [files] under the `lib` of a package at [root].
  void write(String root, Map<String, String> files) {
    files.forEach((name, text) {
      File(p.join(root, 'lib', name))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    });
  }

  void writeConfig(String root, Map<String, String> packages) {
    final String entries = packages.entries
        .map(
          (e) =>
              '{"name": "${e.key}", "rootUri": "${p.toUri(e.value)}", '
              '"packageUri": "lib/", "languageVersion": "3.14"}',
        )
        .join(', ');
    File(p.join(root, '.dart_tool', 'package_config.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages": [$entries]}');
  }

  /// Summarizes the one library [text] of [package] in [dir].
  Future<({int code, String printed, File summary})> summarize(
    Directory dir,
    String package,
    String text, {
    List<String> summaries = const [],
    fs.ResourceProvider? resourceProvider,
  }) async {
    final String root = p.join(dir.path, package);
    write(root, {'$package.dart': text});
    writeConfig(root, {package: root});
    final summary = File(p.join(dir.path, '$package.sum'));
    final ({int code, String printed}) made = await request([
      'summarize',
      '--sdk',
      _sdkDir.path,
      '--sdk-summary',
      sdkSummary,
      '--packages',
      p.join(root, '.dart_tool', 'package_config.json'),
      for (final String s in summaries) ...['--summary', s],
      '--source',
      p.join(root, 'lib', '$package.dart'),
      '--uri',
      'package:$package/$package.dart',
      '--out',
      summary.path,
    ], resourceProvider: resourceProvider);
    return (code: made.code, printed: made.printed, summary: summary);
  }

  /// Analyzes a package `app` of [files] whose dependencies are the
  /// [summaries], or the packages whose roots are in [sources]. [options] are
  /// those of its `lib`.
  Future<({int code, String printed, bool stamped})> analyze(
    Directory dir,
    Map<String, String> files, {
    List<String> summaries = const [],
    Map<String, String> sources = const {},
    String? options,
    fs.ResourceProvider? resourceProvider,
  }) async {
    final String root = dir.createTempSync('app').path;
    write(root, files);
    if (options != null) write(root, {'analysis_options.yaml': options});
    writeConfig(root, {'app': root, ...sources});
    File(p.join(root, 'analysis_options.yaml')).writeAsStringSync('');
    final stamp = File(p.join(root, 'stamp'));
    final ({int code, String printed}) done = await request([
      'analyze',
      '--sdk',
      _sdkDir.path,
      '--sdk-summary',
      sdkSummary,
      '--project',
      root,
      for (final String s in summaries) ...['--summary', s],
      for (final String name in files.keys) ...['--source', 'lib/$name'],
      '--stamp',
      stamp.path,
    ], resourceProvider: resourceProvider);
    return (
      code: done.code,
      printed: done.printed,
      stamped: stamp.existsSync(),
    );
  }

  /// The `<line>:<column> <code>` of each finding in [printed], all of which
  /// must be in `lib/app.dart`, in the file's order.
  List<String> findings(String printed) {
    final List<(int, int, String)> found = [
      for (final RegExpMatch m in RegExp(
        r'^ *(?:error|warning|info) - (.*?):(\d+):(\d+) - .* - (\w+)$',
        multiLine: true,
      ).allMatches(printed))
        () {
          expect(m[1], 'lib/app.dart', reason: printed);
          return (int.parse(m[2]!), int.parse(m[3]!), m[4]!);
        }(),
    ]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
    return [for (final (line, column, code) in found) '$line:$column $code'];
  }

  /// Expects [app], which imports `dep`, to have the findings [expected]
  /// from the dependency's summary and, printed alike, from its source.
  Future<void> expectBothModes(String app, List<String> expected) async {
    final Directory dir = fresh();
    final text = "import 'package:dep/dep.dart';\n$app";
    final ({int code, String printed, File summary}) dep = await summarize(
      dir,
      'dep',
      _dep,
    );
    expect(dep.code, 0, reason: dep.printed);
    final ({int code, String printed, bool stamped}) source = await analyze(
      dir,
      {'app.dart': text},
      sources: {'dep': p.join(dir.path, 'dep')},
    );
    expect(findings(source.printed), expected, reason: source.printed);
    final ({int code, String printed, bool stamped}) summary = await analyze(
      dir,
      {'app.dart': text},
      summaries: [dep.summary.path],
    );
    expect(summary.printed, source.printed);
    expect(summary.code, 1);
    // No place in the dependency, whose offsets are made up.
    expect(summary.printed, isNot(contains('dep.dart')));
  }

  const notBase = 'subtype_of_base_or_final_is_not_base_final_or_sealed';
  const outside = 'invalid_use_of_type_outside_library';

  test('a subtype of a base or final class or mixin of a summary that is not '
      'one itself', () async {
    await expectBothModes(
      '''
class C1 extends B {}
class C2 with M {}
mixin M1 on B {}
class C3 implements B {}
class C4 implements M {}
class C5 extends F {}
class C6 implements S {}
class C7 implements SF {}
base class Fine extends B {}
''',
      [
        '2:7 $notBase',
        '3:7 $notBase',
        '4:7 $notBase',
        '5:7 $notBase',
        '5:21 $outside',
        '6:7 $notBase',
        '6:21 $outside',
        '7:18 $outside',
        // The sealed class, and the base class it extends.
        '8:21 $outside',
        '8:21 $outside',
        '9:21 $outside',
      ],
    );
  });

  test('why a property of a summary was not promoted', () async {
    const unchecked = 'unchecked_use_of_nullable_value';
    await expectBothModes(
      '''
int f1(N n) => n.value == null ? 0 : n.value.length;
int f2(N n) => n.mutable == null ? 0 : n.mutable.length;
int f3(N n) => n.getter == null ? 0 : n.getter.length;
int f4(N n) => n.extended == null ? 0 : n.extended.length;
int f5(Declaring d) => d.value == null ? 0 : d.value.length;
int f6(Wrapper w) => w.value == null ? 0 : w.value.length;
final f7 = (N n) => n.value == null ? 0 : n.value.length;
''',
      [
        '2:46 $unchecked',
        '3:50 $unchecked',
        '4:48 $unchecked',
        '5:52 $unchecked',
        '6:54 $unchecked',
        '7:52 $unchecked',
        '8:51 $unchecked',
      ],
    );
  });

  test(
    "the SDK's declarations, which both modes read from a summary",
    () async {
      await expectBothModes(
        '''
import 'dart:collection';
class E extends LinkedListEntry<E> {}
int f(ArgumentError e) => e.name == null ? 0 : e.name.length;
N? n;
''',
        ['3:7 $notBase', '4:55 unchecked_use_of_nullable_value'],
      );
    },
  );

  test('an inferred type is summarized when its expression uses a property '
      'that was not promoted', () async {
    final Directory dir = fresh();
    final String dep = (await summarize(dir, 'dep', _dep)).summary.path;
    final ({int code, String printed, File summary}) made = await summarize(
      dir,
      'middle',
      "import 'package:dep/dep.dart';\n"
          'final f = (N n) => n.value == null ? 0 : n.value.length;\n',
      summaries: [dep],
    );
    expect(made.code, 0, reason: made.printed);
  });

  test('a body, a comment and a position of a dependency are not in its '
      'summary', () async {
    final ({int code, String printed, File summary}) before = await summarize(
      fresh(),
      'dep',
      '$_dep\nint g() => 1;\n',
    );
    final ({int code, String printed, File summary}) after = await summarize(
      fresh(),
      'dep',
      '// A comment that moves everything.\n\n'
          '${_dep.replaceAll('=> null', '=> "${'x' * 300}"')}'
          '\n/// Documentation.\nint g() => 2;\n',
    );
    expect(before.code, 0, reason: before.printed);
    expect(after.code, 0, reason: after.printed);
    expect(after.summary.readAsBytesSync(), before.summary.readAsBytesSync());
  });

  group('without the offsets the analyzer throws:', () {
    setUp(() => giveSummaryOffsets = false);
    tearDown(() => giveSummaryOffsets = true);

    const warned = 'String f() => 1;\n';

    test('the library it analyzes is named, and the others analyzed', () async {
      final ({int code, String printed, bool stamped}) got = await analyze(
        fresh(),
        {
          'a.dart': warned,
          'b.dart': 'part "b_part.dart";\n',
          'b_part.dart':
              'part of "b.dart";\nint f(ArgumentError e) => '
              'e.name == null ? 0 : e.name.length;\n',
          'c.dart': 'import "b.dart";\nString g(ArgumentError e) => f(e);\n',
        },
      );
      expect(got.code, 1);
      expect(got.stamped, isFalse);
      expect(
        'the analyzer failed on '.allMatches(got.printed),
        hasLength(1),
        reason: got.printed,
      );
      expect(
        got.printed,
        contains(
          'analyzer_summary: the analyzer failed on lib/b.dart: '
          'Null check operator used on a null value\n',
        ),
      );
      expect(got.printed, contains('error - lib/a.dart:1:15 - '));
      expect(got.printed, contains('error - lib/c.dart:2:30 - '));
      expect(got.printed, contains('2 issues found.'));
    });

    const unlinkable =
        'final f = (ArgumentError e) => '
        'e.name == null ? 0 : e.name.length;\n';

    test('the library it links is named, and those that do not depend on it '
        'analyzed', () async {
      final ({int code, String printed, bool stamped}) got = await analyze(
        fresh(),
        {
          'a.dart': 'import "b.dart";\n$warned',
          'b.dart': 'export "c.dart";\n',
          'c.dart': unlinkable,
          'd.dart': warned,
        },
      );
      expect(got.code, 1);
      expect(got.stamped, isFalse);
      expect(
        got.printed,
        contains(
          'analyzer_summary: the analyzer failed on lib/c.dart: '
          'Null check operator used on a null value\n',
        ),
      );
      expect(
        got.printed,
        contains(
          'analyzer_summary: not analyzed, as they depend on it: '
          '2 other files\n',
        ),
      );
      expect(got.printed, contains('error - lib/d.dart:1:15 - '));
      expect(got.printed, contains('1 issue found.'));
    });

    // `dart analyze` does not open a library that is excluded, unless one it
    // analyzes needs it.
    group('an excluded library', () {
      const unresolvable =
          'int h(ArgumentError e) => e.name == null ? 0 : e.name.length;\n';
      String excluding(String pattern) =>
          'analyzer:\n  exclude:\n    - "$pattern"\n';

      for (final pattern in ['gen', 'gen/**', '**/*.g.dart']) {
        for (final (how, throwing) in [
          ('analyzes', unresolvable),
          ('links', unlinkable),
        ]) {
          test('that it $how fails nothing: $pattern', () async {
            final files = {
              'a.dart': 'int f() => 1;\n',
              'gen/b.g.dart': '$throwing$warned',
            };
            final ({int code, String printed, bool stamped}) got =
                await analyze(fresh(), files, options: excluding(pattern));
            expect(got.printed, isNot(contains('failed on')));
            expect(got.code, 0, reason: got.printed);
            expect(got.stamped, isTrue);

            // It does throw.
            final ({int code, String printed, bool stamped}) all =
                await analyze(fresh(), files);
            expect(all.code, 1);
            expect(all.printed, contains('failed on lib/gen/b.g.dart: '));
          });
        }
      }

      test('that an analyzed one imports fails nothing as its bodies are not '
          'analyzed', () async {
        final ({int code, String printed, bool stamped}) got = await analyze(
          fresh(),
          {
            'a.dart': 'import "gen/b.dart";\nint f() => h(ArgumentError());\n',
            'gen/b.dart': unresolvable,
          },
          options: excluding('gen/**'),
        );
        expect(got.code, 0, reason: got.printed);
        expect(got.stamped, isTrue);
      });

      test('that an analyzed one needs and it cannot link is named', () async {
        final ({int code, String printed, bool stamped}) got = await analyze(
          fresh(),
          {
            'a.dart': 'import "gen/b.dart";\n$warned',
            'c.dart': warned,
            'gen/b.dart': '$unlinkable$warned',
            // Excluded as well: not counted.
            'gen/d.dart': 'import "b.dart";\n',
          },
          options: excluding('gen/**'),
        );
        expect(got.code, 1);
        expect(got.stamped, isFalse);
        expect(got.printed, contains('failed on lib/gen/b.dart: '));
        expect(got.printed, contains('depend on it: 1 other files\n'));
        expect(got.printed, contains('error - lib/c.dart:1:15 - '));
        expect(got.printed, contains('1 issue found.'));
      });

      test('is named when a part of it is analyzed, and the other way '
          'round', () async {
        for (final (library, part) in [
          ('gen/b.dart', 'p.dart'),
          ('p.dart', 'gen/b.dart'),
        ]) {
          String to(String target, String from) =>
              p.posix.relative(target, from: p.posix.dirname(from));
          final ({int code, String printed, bool stamped}) got = await analyze(
            fresh(),
            {
              'c.dart': warned,
              library: 'part "${to(part, library)}";\n$unresolvable',
              part: 'part of "${to(library, part)}";\n',
            },
            options: excluding('gen/**'),
          );
          expect(got.code, 1);
          expect(got.stamped, isFalse);
          expect(got.printed, contains('failed on lib/$library: '));
          expect(got.printed, contains('error - lib/c.dart:1:15 - '));
          expect(got.printed, contains('1 issue found.'));
        }
      });
    });

    test('a library to summarize is named', () async {
      final ({int code, String printed, File summary}) got = await summarize(
        fresh(),
        'dep',
        unlinkable,
      );
      expect(got.code, 1);
      expect(got.summary.existsSync(), isFalse);
      expect(
        got.printed,
        startsWith(
          'analyzer_summary: the analyzer failed on package:dep/dep.dart: '
          'Null check operator used on a null value\n',
        ),
      );
    });
  });

  group('reads each summary once per request', () {
    test('analyze reads each dependency and SDK summary once', () async {
      final Directory dir = fresh();
      final File dep1 = (await summarize(
        dir,
        'dep1',
        'base class B {}\n',
      )).summary;
      final File dep2 = (await summarize(
        dir,
        'dep2',
        'int f(ArgumentError e) => e.name == null ? 0 : e.name.length;\n',
      )).summary;

      final spy = _CountingResourceProvider(PhysicalResourceProvider.INSTANCE);
      final ({int code, String printed, bool stamped}) got = await analyze(
        dir,
        {
          'app.dart':
              "import 'package:dep1/dep1.dart';\n"
              "import 'package:dep2/dep2.dart';\n"
              'class C extends B {}\n'
              'int g() => f(ArgumentError());\n',
        },
        summaries: [dep1.path, dep2.path],
        resourceProvider: spy,
      );
      expect(got.code, 1, reason: got.printed);
      expect(got.printed, contains('subtype_of_base_or_final'));
      expect(spy.readCount(dep1.path), 1);
      expect(spy.readCount(dep2.path), 1);
      expect(spy.readCount(sdkSummary), 1);
    });

    test('summarize reads each dependency and SDK summary once', () async {
      final Directory dir = fresh();
      final File dep1 = (await summarize(dir, 'dep1', 'class A {}\n')).summary;
      final File dep2 = (await summarize(dir, 'dep2', 'class B {}\n')).summary;

      final spy = _CountingResourceProvider(PhysicalResourceProvider.INSTANCE);
      final ({int code, String printed, File summary}) got = await summarize(
        dir,
        'mid',
        "import 'package:dep1/dep1.dart';\n"
            "import 'package:dep2/dep2.dart';\n"
            'class M extends A { B? b; }\n',
        summaries: [dep1.path, dep2.path],
        resourceProvider: spy,
      );
      expect(got.code, 0, reason: got.printed);
      expect(spy.readCount(dep1.path), 1);
      expect(spy.readCount(dep2.path), 1);
      expect(spy.readCount(sdkSummary), 1);
    });

    test(
      'InSummarySource.summaryPath order and file-aware resolution match',
      () async {
        final Directory dir = fresh();
        final File dep1 = (await summarize(
          dir,
          'dep1',
          'int one() => 1;\n',
        )).summary;
        final File dep2 = (await summarize(
          dir,
          'dep2',
          'int two() => 2;\n',
        )).summary;

        // Overlapping library `package:dup/dup.dart` in two summaries: the
        // later summary in `--summary` order must win, matching
        // `ContextBuilderImpl(librarySummaryPaths: ...)`.
        final Directory dirFirst = fresh();
        final File first = (await summarize(
          dirFirst,
          'dup',
          'int dupVal() => 1;\n',
        )).summary;
        final Directory dirSecond = fresh();
        final File second = (await summarize(
          dirSecond,
          'dup',
          'int dupVal() => 2;\n',
        )).summary;

        Future<Map<String, String?>> inspectSummaryPaths(
          List<String> summaryArgs,
        ) async {
          final seen = <String, String?>{};
          final void Function(AnalysisContextCollection)? prevHook =
              onContextCollectionDisposed;
          onContextCollectionDisposed = (AnalysisContextCollection collection) {
            final AnalysisDriver driver =
                (collection.contexts.single as DriverBasedAnalysisContext)
                    .driver;
            for (final uri in [
              'package:dep1/dep1.dart',
              'package:dep2/dep2.dart',
              'package:dup/dup.dart',
            ]) {
              final Source? src = driver.sourceFactory.forUri(uri);
              seen[uri] = src is InSummarySource ? src.summaryPath : null;
            }
            // Relative `file:` import into dep1's `lib/` directory.
            final String dep1FilePath = p.join(
              dir.path,
              'dep1',
              'lib',
              'dep1.dart',
            );
            final Source? fileSrc = driver.sourceFactory.forUri2(
              p.toUri(dep1FilePath),
            );
            seen['file:dep1'] = fileSrc is InSummarySource
                ? fileSrc.summaryPath
                : null;
          };
          try {
            // Configure `app` with package `dep1` mapped so `file:` ->
            // `package:dep1/dep1.dart` resolves via `_FileAwareInSummaryUriResolver`.
            await analyze(
              dir,
              {
                'app.dart':
                    "import 'package:dep1/dep1.dart';\n"
                    "import 'package:dep2/dep2.dart';\n"
                    "import 'package:dup/dup.dart';\n"
                    'int f() => one() + two() + dupVal();\n',
              },
              summaries: summaryArgs,
              sources: {'dep1': p.join(dir.path, 'dep1')},
            );
          } finally {
            onContextCollectionDisposed = prevHook;
          }
          return seen;
        }

        final Map<String, String?> forward = await inspectSummaryPaths([
          dep1.path,
          dep2.path,
          first.path,
          second.path,
        ]);
        expect(forward['package:dep1/dep1.dart'], p.normalize(dep1.path));
        expect(forward['package:dep2/dep2.dart'], p.normalize(dep2.path));
        expect(forward['package:dup/dup.dart'], p.normalize(second.path));
        expect(forward['file:dep1'], p.normalize(dep1.path));

        final Map<String, String?> reversed = await inspectSummaryPaths([
          second.path,
          first.path,
          dep2.path,
          dep1.path,
        ]);
        expect(reversed['package:dup/dup.dart'], p.normalize(first.path));
      },
    );

    test('readSummariesWithOffsets clears preReadSummariesOf on first use and '
        'falls back to provider when SDK or pre-read bundle is absent', () async {
      final Directory dir = fresh();
      final File dep = (await summarize(
        dir,
        'dep',
        'int before() => 1;\n',
      )).summary;
      final spy = _CountingResourceProvider(PhysicalResourceProvider.INSTANCE);

      late AnalysisDriver capturedDriver;
      final void Function(AnalysisContextCollection)? prevHook =
          onContextCollectionDisposed;
      onContextCollectionDisposed = (AnalysisContextCollection collection) {
        capturedDriver =
            (collection.contexts.single as DriverBasedAnalysisContext).driver;
      };
      try {
        final ({int code, String printed, bool stamped}) first = await analyze(
          dir,
          {
            'app.dart':
                "import 'package:dep/dep.dart';\nint f() => before();\n",
          },
          summaries: [dep.path],
          resourceProvider: spy,
        );
        expect(first.code, 0, reason: first.printed);
      } finally {
        onContextCollectionDisposed = prevHook;
      }

      // First request consumed `preReadSummariesOf` and read each summary once.
      expect(preReadSummariesOf[capturedDriver], isNull);
      expect(spy.readCount(dep.path), 1);
      expect(spy.readCount(sdkSummary), 1);

      // Overwrite `dep.sum` on disk and simulate a fresh library context on
      // the same driver (like `_replaceLibraryContext`): it must read fresh
      // bytes from `provider` for both `dep.sum` and `sdkSummary`.
      final File updatedDep = (await summarize(
        fresh(),
        'dep',
        'String after() => "";\n',
      )).summary;
      dep.writeAsBytesSync(updatedDep.readAsBytesSync());

      capturedDriver.clearLibraryContext();
      readSummariesWithOffsets(capturedDriver);
      expect(spy.readCount(dep.path), 2);
      expect(spy.readCount(sdkSummary), 2);
      expect(
        capturedDriver.libraryContext.elementFactory
            .libraryOfUri2(Uri.parse('package:dep/dep.dart'))
            .topLevelFunctions
            .map((f) => f.name),
        contains('after'),
      );

      // If `preReadSummariesOf` only has dependency bundles (e.g., when
      // `sdkSummaryPath` was null or `sdk.bundle` was absent), SDK summary
      // falls back to reading from `provider`.
      preReadSummariesOf[capturedDriver] = {
        p.normalize(dep.path): PackageBundleReader(dep.readAsBytesSync()),
      };
      capturedDriver.clearLibraryContext();
      readSummariesWithOffsets(capturedDriver);
      expect(preReadSummariesOf[capturedDriver], isNull);
      expect(spy.readCount(dep.path), 2);
      expect(spy.readCount(sdkSummary), 3);
    });
  });
}

/// Resource provider wrapper counting `readAsBytesSync()` calls per normalized path.
final class _CountingResourceProvider implements fs.ResourceProvider {
  _CountingResourceProvider(this._delegate);

  final fs.ResourceProvider _delegate;
  final Map<String, int> byteReads = <String, int>{};

  String _norm(String rawPath) =>
      pathContext.normalize(pathContext.absolute(rawPath));

  int readCount(String rawPath) => byteReads[_norm(rawPath)] ?? 0;

  void _recordRead(String rawPath) {
    final String norm = _norm(rawPath);
    byteReads[norm] = (byteReads[norm] ?? 0) + 1;
  }

  @override
  p.Context get pathContext => _delegate.pathContext;

  @override
  fs.File getFile(String path) => _CountingFile(this, _delegate.getFile(path));

  @override
  fs.Folder getFolder(String path) =>
      _CountingFolder(this, _delegate.getFolder(path));

  @override
  fs.Link getLink(String path) => _delegate.getLink(path);

  @override
  fs.Resource getResource(String path) => switch (_delegate.getResource(path)) {
    final fs.File f => _CountingFile(this, f),
    final fs.Folder d => _CountingFolder(this, d),
    final fs.Resource other => other,
  };

  @override
  fs.Folder? getStateLocation(String pluginId) =>
      _delegate.getStateLocation(pluginId);
}

final class _CountingFolder with BoundedFolderForwards implements fs.Folder {
  const _CountingFolder(this._provider, this._delegate);

  final _CountingResourceProvider _provider;
  final fs.Folder _delegate;

  @override
  fs.Folder get folderDelegate => _delegate;

  @override
  fs.ResourceProvider get folderProvider => _provider;

  @override
  fs.Folder wrapFolder(fs.Folder folder) => _CountingFolder(_provider, folder);

  @override
  fs.File wrapFile(fs.File file) => _CountingFile(_provider, file);

  @override
  bool get exists => _delegate.exists;

  @override
  bool get isRoot => _delegate.isRoot;

  @override
  bool contains(String path) => _delegate.contains(path);

  @override
  List<fs.Resource> getChildren() => [
    for (final child in _delegate.getChildren())
      if (child is fs.Folder)
        _CountingFolder(_provider, child)
      else if (child is fs.File)
        _CountingFile(_provider, child)
      else
        child,
  ];

  @override
  bool isOrContains(String path) => _delegate.isOrContains(path);
}

final class _CountingFile with BoundedFileForwards implements fs.File {
  const _CountingFile(this._provider, this._delegate);

  final _CountingResourceProvider _provider;
  final fs.File _delegate;

  @override
  fs.File get fileDelegate => _delegate;

  @override
  fs.Folder wrapFolder(fs.Folder folder) => _CountingFolder(_provider, folder);

  @override
  fs.File wrapFile(fs.File file) => _CountingFile(_provider, file);

  @override
  fs.ResourceProvider get provider => _provider;

  @override
  bool get exists => _delegate.exists;

  @override
  int get lengthSync => _delegate.lengthSync;

  @override
  int get modificationStamp => _delegate.modificationStamp;

  @override
  Uint8List readAsBytesSync() {
    _provider._recordRead(_delegate.path);
    return _delegate.readAsBytesSync();
  }

  @override
  String readAsStringSync() => _delegate.readAsStringSync();
}
