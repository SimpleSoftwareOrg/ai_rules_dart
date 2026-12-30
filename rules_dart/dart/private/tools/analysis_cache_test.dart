// The `analyzer_summary` worker's cache between requests (`analysis_cache.dart`):
// a request served from it prints, exits and writes exactly what one without
// it does, and reads from the store what it did not change.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analyzer_summary.dart';
import 'api_edit_variants.dart';
import 'lib/worker_timing.dart';

final Directory _sdkDir = File(Platform.resolvedExecutable).parent.parent;

/// What the analyzer cannot read back of a constant, in a library that imports `X` twice.
const _unreadConstants = {
  'an ambiguous call': 'const Object c = X(1);',
  'an ambiguous call before a dot': 'const Object c = X(1).i;',
  'an await':
      'class C {\n  const C() : assert(await f() == 1);\n}\n'
      'const Object c = C();',
  'an await before a dot':
      'class C {\n  final int i;\n'
      '  const C([this.i = (await f()).sign]) : assert(i == 1);\n}\n'
      'const Object c = C();',
  'an await two constants share':
      '@X(await f())\nconst Object c = 1, other = 2;',
  'a function type with type parameters':
      'const Object c = <int Function<T>(T)>[];',
  'a function type with such a parameter':
      'const Object c = <int Function(int g<T>(T a))>[];',
};

/// A package with [constant] in one library, which another uses.
Map<String, String> _withUnread(String constant) => {
  'a.dart': 'class X {\n  const X(int i);\n}\n',
  'b.dart': 'class X {\n  const X(int i);\n}\nint f() => 1;\n',
  'c.dart': "import 'a.dart';\nimport 'b.dart';\n$constant\n",
  'd.dart': "import 'c.dart';\nconst Object d = c;\n",
  'e.dart': 'int e() => 1;\n',
};

/// One request's result.
typedef _Run = ({int code, String printed, Map<String, Uint8List?> files});

/// What an analyze request answered, the summaries it lists as unused, and how
/// many entries it stored.
typedef _Checked = ({_Run run, List<String> unused, int entries});

void main() {
  late Directory tmp;
  late File sdkSummary;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('analysis_cache_test');
    sdkSummary = File(p.join(tmp.path, 'sdk.sum'));
    final err = StringBuffer();
    expect(
      await runSingleRequest(
        ['sdk', '--sdk', _sdkDir.path, '--out', sdkSummary.path],
        outSink: err,
        errSink: err,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
      ),
      0,
      reason: '$err',
    );
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  /// Runs [args], with [cache] when given, and reads the files it names as
  /// outputs.
  Future<_Run> run(
    List<String> args, {
    AnalysisCache? cache,
    WorkerTiming? timing,
    Map<String, Uint8List> digests = const {},
  }) async {
    final outputs = <String>[
      for (var i = 0; i + 1 < args.length; i++)
        if (const [
          '--stamp',
          '--out',
          '--digest-out',
          '--unused-inputs-out',
        ].contains(args[i]))
          args[i + 1],
    ];
    for (final o in outputs) {
      if (File(o).existsSync()) File(o).deleteSync();
    }
    final printed = StringBuffer();
    final int code = await runCachedRequest(
      args,
      outSink: printed,
      errSink: printed,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
      analysisCache: cache,
      inputDigests: digests,
      timing: timing,
    );
    return (
      code: code,
      printed: printed.toString(),
      files: {
        for (final String o in outputs)
          o: File(o).existsSync() ? File(o).readAsBytesSync() : null,
      },
    );
  }

  void expectSame(_Run cached, _Run fresh) {
    expect(cached.code, fresh.code, reason: cached.printed);
    expect(cached.printed, fresh.printed);
    for (final String o in fresh.files.keys) {
      expect(cached.files[o], fresh.files[o], reason: o);
    }
  }

  /// Writes package [name]'s package config naming itself (rooted at [root])
  /// and [deps] (rooted beside it), at [configPath].
  void writeConfig(
    String configPath,
    String name,
    String root, {
    List<String> deps = const [],
  }) {
    File(configPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            for (final (n, r) in [
              (name, root),
              for (final d in deps) (d, p.join(tmp.path, d)),
            ])
              {
                'name': n,
                'rootUri': p.toUri(r).toString(),
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
          ],
        }),
      );
  }

  /// The `summarize` arguments of package [name] with [files] below `lib/`.
  List<String> summarizeArgs(
    String name,
    Map<String, String> files, {
    List<String> summaries = const [],
    List<String> deps = const [],
  }) {
    final dir = Directory(p.join(tmp.path, name))..createSync(recursive: true);
    for (final MapEntry(key: String rel, value: String text) in files.entries) {
      File(p.join(dir.path, 'lib', rel))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    final String config = p.join(dir.path, 'package_config.json');
    writeConfig(config, name, dir.path, deps: deps);
    return [
      'summarize',
      '--sdk',
      _sdkDir.path,
      '--sdk-summary',
      sdkSummary.path,
      '--packages',
      config,
      for (final String rel in files.keys) ...[
        '--source',
        p.join(dir.path, 'lib', rel),
      ],
      for (final String rel in files.keys) ...['--uri', 'package:$name/$rel'],
      for (final String s in summaries) ...['--summary', s],
      '--out',
      p.join(dir.path, '$name.sum'),
      '--digest-out',
      p.join(dir.path, '$name.digest'),
      '--unused-inputs-out',
      p.join(dir.path, '$name.unused'),
    ];
  }

  /// The `analyze` arguments of project [name] with [files] below `lib/`,
  /// checked against [summaries] of the packages [deps].
  List<String> analyzeArgs(
    String name,
    Map<String, String> files, {
    List<String> summaries = const [],
    List<String> deps = const [],
  }) {
    final dir = Directory(p.join(tmp.path, name))..createSync(recursive: true);
    for (final MapEntry(key: String rel, value: String text) in files.entries) {
      File(p.join(dir.path, 'lib', rel))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    File(p.join(dir.path, 'analysis_options.yaml'))
        .writeAsStringSync('linter:\n  rules:\n    - avoid_print\n');
    writeConfig(
      p.join(dir.path, '.dart_tool', 'package_config.json'),
      name,
      dir.path,
      deps: deps,
    );
    return [
      'analyze',
      '--sdk',
      _sdkDir.path,
      '--sdk-summary',
      sdkSummary.path,
      for (final String s in summaries) ...['--summary', s],
      '--project',
      dir.path,
      for (final String rel in files.keys) ...[
        '--source',
        p.join(dir.path, 'lib', rel),
      ],
      '--stamp',
      p.join(tmp.path, '$name.analyzed'),
    ];
  }

  /// The staged `summarize` request of package [name] with [files] below
  /// `lib/`, as the summary action makes it, and the digests of its inputs.
  ({List<String> args, Map<String, Uint8List> digests, String stage})
  stagedSummarize(
    String name,
    Map<String, String> files, {
    Map<String, String> summaries = const {},
  }) {
    final String dir = p.join(tmp.path, name);
    final String stage = p.join(dir, 'stage');
    final inputs = <String>[sdkSummary.path, ...summaries.values];
    for (final MapEntry(key: String rel, value: String text) in files.entries) {
      final String path = p.join(dir, 'in', 'lib', rel);
      File(path)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
      inputs.add(path);
    }
    return (
      args: [
        'summarize',
        '--sdk',
        _sdkDir.path,
        '--stage-dir',
        stage,
        '--summary-root',
        stage,
        '--packages',
        p.join(stage, '$name.package_config.json'),
        '--out',
        p.join(dir, '$name.sum'),
        '--digest-out',
        p.join(dir, '$name.digest'),
        '--unused-inputs-out',
        p.join(dir, '$name.unused'),
        '--sdk-summary',
        sdkSummary.path,
        for (final String rel in files.keys) ...[
          '--source',
          p.join(stage, 'lib', rel),
          '--stage-from',
          p.join(dir, 'in', 'lib', rel),
          '--uri',
          'package:$name/$rel',
        ],
        '--package-record',
        '$name\t\t3.0',
        '--own-root',
        '$name\t$stage',
        for (final MapEntry(key: String dep, value: String sum)
            in summaries.entries) ...[
          '--summary',
          sum,
          '--package-record',
          '$dep\tlib\t3.0',
        ],
      ],
      digests: {
        for (final String path in inputs)
          p.normalize(path): Uint8List.fromList(
            sha256.convert(File(path).readAsBytesSync()).bytes,
          ),
      },
      stage: stage,
    );
  }

  /// A package of [n] libraries in a chain, each calling the one before.
  Map<String, String> chain(String prefix, int n, {String body = '1'}) => {
    for (var i = 0; i < n; i++)
      'f$i.dart': [
        if (i > 0) "import 'f${i - 1}.dart';",
        'int ${prefix}F$i() => ${i > 0 ? '${prefix}F${i - 1}() + ' : ''}$body;',
        if (i == n - 1) "void ${prefix}Log() { print('x'); }",
      ].join('\n'),
  };

  test('a repeated analysis reads everything from the store', () async {
    final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
    final List<String> args = analyzeArgs('repeat', chain('r', 20));
    final _Run fresh = await run(args);
    expect(fresh.printed, contains('avoid_print'));
    final first = WorkerTiming('t');
    expectSame(await run(args, cache: cache, timing: first), fresh);
    final second = WorkerTiming('t');
    expectSame(await run(args, cache: cache, timing: second), fresh);
    expect(second.line(), contains('puts=0'));
    expect(second.line(), isNot(contains('hits=0')));
  });

  test('a body edit re-resolves only the edited library', () async {
    final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
    final Map<String, String> files = chain('b', 20);
    await run(analyzeArgs('body', files), cache: cache);
    files['f3.dart'] = files['f3.dart']!.replaceFirst('+ 1;', '+ 2;');
    final List<String> edited = analyzeArgs('body', files);
    final timing = WorkerTiming('t');
    expectSame(
      await run(edited, cache: cache, timing: timing),
      await run(edited),
    );
    // The edited file's resolved unit, and nothing else's, is written again.
    final int puts = int.parse(
      RegExp(r'puts=(\d+)').firstMatch(timing.line())!.group(1)!,
    );
    expect(puts, lessThanOrEqualTo(3), reason: timing.line());
  });

  test('an analysis sees a changed dependency summary, which the analyzer keys do not', () async {
    final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
    final List<String> depArgs = summarizeArgs('dep', {
      'd.dart': 'int answer() => 42;\n',
    });
    expect((await run(depArgs)).code, 0);
    final String depSum = p.join(tmp.path, 'dep', 'dep.sum');
    final List<String> userArgs = analyzeArgs(
      'user',
      {'u.dart': "import 'package:dep/d.dart';\nint use() => answer();\n"},
      summaries: [depSum],
      deps: ['dep'],
    );
    final _Run clean = await run(userArgs, cache: cache);
    expect(clean.code, 0, reason: clean.printed);

    // The dependency's API changes; the user's own files do not.
    final List<String> renamed = summarizeArgs('dep', {
      'd.dart': 'int question() => 42;\n',
    });
    expect((await run(renamed)).code, 0);
    final _Run cached = await run(userArgs, cache: cache);
    expectSame(cached, await run(userArgs));
    expect(cached.printed, contains('undefined_function'));
  });

  group('analyze --unused-inputs-out', () {
    /// Writes `base`, `mid` (which extends it) and `other`, with [base] as
    /// `base`'s source, and returns their summaries.
    Future<List<String>> summaries(
      String base, {
      String midText =
          "import 'package:base/x.dart';\nclass Mid extends Base {}\n",
    }) async {
      String sum(String name) => p.join(tmp.path, name, '$name.sum');
      final sources = <String, (String, List<String>)>{
        'base': (base, const []),
        'mid': (midText, const ['base']),
        'other': ('int o() => 1;\n', const []),
      };
      for (final MapEntry(key: String name, value: (String text, deps))
          in sources.entries) {
        final _Run r = await run(
          summarizeArgs(
            name,
            {'x.dart': text},
            summaries: [for (final d in deps) sum(d)],
            deps: deps,
          ),
        );
        expect(r.code, 0, reason: r.printed);
      }
      return [for (final String name in sources.keys) sum(name)];
    }

    const base = 'class Base { int f() => 1; }\n';
    final user = <String, String>{
      'u.dart': "import 'package:mid/x.dart';\nint use() => Mid().f();\n",
      'v.dart': 'int v() => 1;\n',
    };
    List<String> args(
      String name,
      Map<String, String> files,
      List<String> sums,
    ) => [
      ...analyzeArgs(
        name,
        files,
        summaries: sums,
        deps: ['base', 'mid', 'other'],
      ),
      '--unused-inputs-out',
      p.join(tmp.path, '$name.analyzed.unused'),
    ];
    List<String> unused(_Run r) => [
      for (final String line
          in utf8
              .decode(r.files.values.last!)
              .split('\n')
              .where((l) => l.isNotEmpty))
        p.basename(line),
    ];

    test('lists the summary no library of was read', () async {
      final List<String> sums = await summaries(base);
      final _Run r = await run(args('list', user, sums));
      expect(r.code, 0, reason: r.printed);
      expect(unused(r), ['other.sum']);
    });

    test('names what results from the store had read', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      final List<String> sums = await summaries(base);
      expect(unused(await run(args('kept', user, sums), cache: cache)), [
        'other.sum',
      ]);
      // u.dart, the only one to read mid and base, is not resolved again.
      final timing = WorkerTiming('t');
      final _Run r = await run(
        args('kept', {...user, 'v.dart': 'int v() => 2;\n'}, sums),
        cache: cache,
        timing: timing,
      );
      expect(r.code, 0, reason: r.printed);
      expect(timing.line(), isNot(contains('hits=0')));
      expect(unused(r), ['other.sum']);
      // A listed summary changed no result; one not listed may.
      final _Run broken = await run(
        args(
          'kept',
          user,
          await summaries("class Base { String f() => ''; }\n"),
        ),
        cache: cache,
      );
      expect(broken.code, isNot(0));
      expect(unused(broken), ['other.sum']);
    });

    test('is empty for results another worker stored', () async {
      final dir = Directory(p.join(tmp.path, 'unused_disk'))..createSync();
      AnalysisCache open() => AnalysisCache(
        maxBytes: 256 << 20,
        storeMinInputs: 0,
        disk: DiskTier(dir.path, maxBytes: 64 << 20),
      );
      final List<String> sums = await summaries(base);
      final AnalysisCache first = open();
      expect(unused(await run(args('disk', user, sums), cache: first)), [
        'other.sum',
      ]);
      await first.store.disk!.flush();
      final _Run r = await run(args('disk', user, sums), cache: open());
      expect(r.code, 0, reason: r.printed);
      expect(unused(r), isEmpty);
    });

    test('is empty while an import or docImport has no library', () async {
      final List<String> sums = await summaries(base);
      final _Run doc = await run(
        args('docs', {
          'u.dart': "/// @docImport 'package:other/missing.dart';\nlibrary;\n",
        }, sums),
      );
      expect(unused(doc), isEmpty);
      final _Run imp = await run(
        args('imp', {
          'u.dart': "import 'package:other/missing.dart';\nint f() => 1;\n",
        }, sums),
      );
      expect(unused(imp), isEmpty);
    });

    test('marks re-exported transitive summary as used', () async {
      final List<String> sums = await summaries(
        base,
        midText:
            "export 'package:base/x.dart';\nclass MidOnly { int m() => 1; }\n",
      );
      final _Run r = await run(
        args('reexport', {
          'u.dart':
              "import 'package:mid/x.dart';\nint use() => MidOnly().m();\n",
        }, sums),
      );
      expect(r.code, 0, reason: r.printed);
      expect(unused(r), ['other.sum']);
    });

    test(
      'is the same with fineDependencies where no session is kept',
      () async {
        Future<_Checked> check({required bool fine}) async {
          final cache = AnalysisCache(
            maxBytes: 256 << 20,
            storeMinInputs: 0,
            fineDependencies: fine,
          );
          addTearDown(cache.clear);
          final _Run r = await run(
            args('fine', user, await summaries(base)),
            cache: cache,
          );
          return (run: r, unused: unused(r), entries: cache.store.length);
        }

        final _Checked off = await check(fine: false);
        final _Checked on = await check(fine: true);
        expect(off.run.code, 0, reason: off.run.printed);
        expectSame(on.run, off.run);
        expect(off.unused, isNotEmpty);
        expect(on.unused, off.unused);
        // The manifests of the summaries' libraries would be entries, too.
        expect(on.entries, off.entries);
      },
    );

    test('is empty for an orphan part file', () async {
      final List<String> sums = await summaries(base);
      final _Run r = await run(
        args('orphan_part', {'p.dart': "part of 'missing.dart';\n"}, sums),
      );
      expect(unused(r), isEmpty);
    });

    test(
      'is empty after an incomplete analysis before hitting the store',
      () async {
        final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
        final List<String> sums = await summaries(base);
        // incomplete.sum claims package:incomplete/z.dart so analyzing z.dart
        // returns NotPathOfUriResult after u.dart has already written to store.
        expect(
          (await run(
            summarizeArgs('incomplete', {'z.dart': 'int z() => 1;\n'}),
          )).code,
          0,
        );
        final List<String> withClaim = [
          ...sums,
          p.join(tmp.path, 'incomplete', 'incomplete.sum'),
        ];
        final _Run failed = await run(
          args('incomplete', {...user, 'z.dart': 'int z() => 1;\n'}, withClaim),
          cache: cache,
        );
        expect(failed.code, isNot(0));
        expect(failed.printed, contains('NotPathOfUriResult'));
        expect(unused(failed), isEmpty);
        // Removing z.dart shares the salt and hits u.dart in store; because
        // the prior run did not complete, no unused summary is listed.
        File(p.join(tmp.path, 'incomplete', 'lib', 'z.dart')).deleteSync();
        final timing = WorkerTiming('t');
        final _Run next = await run(
          args('incomplete', user, withClaim),
          cache: cache,
          timing: timing,
        );
        expect(next.code, 0, reason: next.printed);
        expect(timing.line(), isNot(contains('hits=0')));
        expect(unused(next), isEmpty);
      },
    );
  });

  test(
    'a summary after a body edit reuses the linked bundles and the unused list',
    () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      expect(
        (await run(summarizeArgs('lib0', {'a.dart': 'int a() => 1;\n'}))).code,
        0,
      );
      expect(
        (await run(summarizeArgs('lib1', {'b.dart': 'int b() => 1;\n'}))).code,
        0,
      );
      final List<String> sums = [
        p.join(tmp.path, 'lib0', 'lib0.sum'),
        p.join(tmp.path, 'lib1', 'lib1.sum'),
      ];
      final Map<String, String> files = chain('s', 20)
        ..['f0.dart'] = "import 'package:lib0/a.dart';\nint sF0() => a();\n";
      List<String> args() =>
          summarizeArgs('big', files, summaries: sums, deps: ['lib0', 'lib1']);

      final first = WorkerTiming('t');
      final _Run cold = await run(args(), cache: cache, timing: first);
      expect(first.line(), contains('memo=miss'));
      expect(cold.files.values.last, isNotNull);
      expect(utf8.decode(cold.files.values.last!), contains('lib1.sum'));

      files['f7.dart'] = files['f7.dart']!.replaceFirst('+ 1;', '+ 5;');
      final warm = WorkerTiming('t');
      final _Run cached = await run(args(), cache: cache, timing: warm);
      expect(warm.line(), contains('memo=hit'));
      expectSame(cached, await run(args()));

      // An API edit links from source again.
      files['f7.dart'] = '${files['f7.dart']!}\nint extra() => 0;';
      final api = WorkerTiming('t');
      final _Run apiRun = await run(args(), cache: cache, timing: api);
      expect(api.line(), contains('memo=miss'));
      expectSame(apiRun, await run(args()));
    },
  );

  test(
    '--verify-analysis-cache passes a request the cache serves right',
    () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        verify: true,
        storeMinInputs: 0,
      );
      final List<String> args = analyzeArgs('verified', chain('v', 5));
      final timing = WorkerTiming('t');
      final _Run r = await run(args, cache: cache, timing: timing);
      expect(r.code, 0, reason: r.printed);
      expect(timing.line(), contains('verify=same'));
    },
  );

  test(
    'the worker flags set the budget, verification, or turn the store off',
    () {
      final args = [
        '--analysis-cache-mb=12',
        '--verify-analysis-cache',
        '--analysis-store-min-inputs=7',
        '--analysis-let-go-mb=900',
        '--x',
      ];
      final AnalysisCache? cache = takeAnalysisCacheFlags(args);
      expect(args, ['--x']);
      expect(cache!.store.maxBytes, 12 << 20);
      expect(cache.verify, isTrue);
      expect(cache.storeMinInputs, 7);
      expect(cache.letGoMb, 900);
      expect(takeAnalysisCacheFlags(['--analysis-cache-mb=0']), isNull);
      final AnalysisCache defaults = takeAnalysisCacheFlags([])!;
      expect(defaults.store.maxBytes, defaultAnalysisCacheMb << 20);
      expect(defaults.storeMinInputs, defaultAnalysisStoreMinInputs);
      expect(defaults.letGoMb, defaultAnalysisLetGoMb);
      expect(takeAnalysisCacheFlags(['--analysis-let-go-mb=0'])!.letGoMb, 0);
      for (final bad in ['x', '-1', '']) {
        expect(
          () => takeAnalysisCacheFlags(['--analysis-let-go-mb=$bad']),
          throwsFormatException,
        );
      }
      expect(
        takeAnalysisCacheFlags(['--analysis-store-min-inputs=0'])!
            .storeMinInputs,
        0,
      );
      expect(
        () => takeAnalysisCacheFlags(['--analysis-cache-mb=x']),
        throwsFormatException,
      );
      expect(
        () => takeAnalysisCacheFlags(['--analysis-store-min-inputs=x']),
        throwsFormatException,
      );
      expect(
        () => takeAnalysisCacheFlags(['--analysis-store-min-inputs=-1']),
        throwsFormatException,
      );
    },
  );

  test('the store evicts least recently used entries past its budget', () {
    final store = AnalysisByteCache(maxBytes: 10);
    store.put('a', Uint8List(4));
    store.put('b', Uint8List(4));
    expect(store.get('a'), isNotNull);
    store.put('c', Uint8List(4));
    expect(store.get('b'), isNull);
    expect(store.get('a'), isNotNull);
    expect(store.bytes, 8);
    store.put('huge', Uint8List(11));
    expect(store.get('huge'), isNull);
  });

  test('a linked cycle that loses something when stored is given only while '
      'its elements are there', () {
    final cache = AnalysisByteCache(maxBytes: 1 << 20);
    final store = SaltedByteStore(cache, 'salt');
    final linked = Uint8List.fromList([1]);
    store.loading = const _Loading(loses: true);
    expect(store.putGet('a.linked', linked), linked);
    expect(store.get('a.linked'), isNull);
    store.loading = const _Loading(loaded: true);
    expect(store.get('a.linked'), linked);
    // The analyzer asks by itself only for what was loaded before.
    store.loading = null;
    expect(store.get('a.linked'), linked);
    expect(SaltedByteStore(cache, 'salt').get('a.linked'), isNull);

    // Linked again, it loses nothing.
    final again = Uint8List.fromList([2]);
    store
      ..loading = const _Loading()
      ..putGet('a.linked', again);
    expect(store.get('a.linked'), again);
    expect(SaltedByteStore(cache, 'salt').get('a.linked'), again);
  });

  test('parsed units are shared across salts, nothing else is', () {
    final store = AnalysisByteCache(maxBytes: 1 << 20);
    final one = SaltedByteStore(store, 'one');
    final two = SaltedByteStore(store, 'two');
    one.putGet('k.unlinked2', Uint8List(1));
    one.putGet('k.linked', Uint8List(1));
    expect(two.get('k.unlinked2'), isNotNull);
    expect(two.get('k.linked'), isNull);
    expect(one.get('k.linked'), isNotNull);
    final unlinkedOnly = SaltedByteStore(
      store,
      'one',
      reads: CacheReads.unlinkedOnly,
    );
    expect(unlinkedOnly.get('k.linked'), isNull);
    expect(unlinkedOnly.get('k.unlinked2'), isNotNull);
  });

  group('summary replay', () {
    /// Runs [files] of [name] with [cache] and without, expects the two to
    /// agree and the stage directory to be left empty, and returns the
    /// cached run's timing line.
    Future<String> both(
      String name,
      Map<String, String> files,
      AnalysisCache cache,
    ) async {
      final ({List<String> args, Map<String, Uint8List> digests, String stage})
      r = stagedSummarize(name, files);
      final timing = WorkerTiming('t');
      final _Run cached = await run(
        r.args,
        cache: cache,
        timing: timing,
        digests: r.digests,
      );
      expect(Directory(r.stage).listSync(), isEmpty);
      final _Run fresh = await run(r.args);
      expectSame(cached, fresh);
      expect(cached.code, 0, reason: cached.printed);
      return timing.line();
    }

    for (final MapEntry(key: what, value: constant)
        in _unreadConstants.entries) {
      test('$what is no error from the store', () async {
        final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
        final ({
          List<String> args,
          Map<String, Uint8List> digests,
          String stage,
        })
        r = stagedSummarize('stored', _withUnread(constant));
        for (final memo in ['miss', 'hit']) {
          // Else the recorded outputs are the answer.
          cache.summaryRecords.clear();
          final timing = WorkerTiming('t');
          final _Run cached = await run(
            r.args,
            cache: cache,
            timing: timing,
            digests: r.digests,
          );
          expect(cached.code, 0, reason: cached.printed);
          expect(timing.line(), contains('memo=$memo'));
          expectSame(cached, await run(r.args));
        }
      });
    }

    test('a body edit writes the recorded outputs', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      final Map<String, String> files = chain('s', 10);
      expect(await both('replay', files, cache), contains('replay=miss'));
      files['f4.dart'] = files['f4.dart']!.replaceFirst('+ 1;', '+ 2;');
      final String line = await both('replay', files, cache);
      expect(line, contains('replay=hit'));
      expect(line, contains('changed=1'));
      // The record follows the edit: the same edit again changes nothing.
      expect(await both('replay', files, cache), contains('changed=0'));
    });

    test('an API edit summarizes again', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      final Map<String, String> files = chain('a', 10);
      await both('api', files, cache);
      files['f4.dart'] = '${files['f4.dart']!}\nint added() => 1;\n';
      expect(await both('api', files, cache), contains('replay=miss'));
      // The record is now the edited API's.
      files['f4.dart'] = files['f4.dart']!.replaceFirst('+ 1;', '+ 3;');
      expect(await both('api', files, cache), contains('replay=hit'));
    });

    test('and so does one beside a body edit in an earlier file', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      final Map<String, String> files = chain('m', 10);
      await both('mixed', files, cache);
      files['f3.dart'] = files['f3.dart']!.replaceFirst('+ 1;', '+ 2;');
      files['f4.dart'] = '${files['f4.dart']!}\nint added() => 1;\n';
      expect(await both('mixed', files, cache), contains('replay=miss'));
    });

    test('a language version comment summarizes again', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      final Map<String, String> files = chain('v', 3);
      await both('version', files, cache);
      files['f1.dart'] = '// @dart=2.19\n${files['f1.dart']!}';
      expect(await both('version', files, cache), contains('replay=miss'));
    });

    test(
      'an edit of a constant of any form of class summarizes again',
      () async {
        final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
        for (final (int i, ConstantShape shape) in constantShapes.indexed) {
          Map<String, String> files(String type) => {
            ...chain('c', 3),
            'c.dart': constantLibrary(shape, type),
          };
          for (final (int j, type) in ['K', 'I', 'K'].indexed) {
            expect(
              await both('constant$i', files(type), cache),
              contains('replay=miss'),
              reason: '$shape, request $j',
            );
          }
        }
      },
    );

    test('a body edit in a class with a primary const constructor writes the recorded outputs', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      Map<String, String> files(int body) => {
        ...chain('p', 3),
        'c.dart':
            '// @dart=3.13\n'
            'class const P() { final int f = 1; int m() => $body; }\n',
      };
      expect(await both('primary', files(1), cache), contains('replay=miss'));
      expect(await both('primary', files(2), cache), contains('replay=hit'));
    });

    test('a request without input digests is not recorded', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      final ({List<String> args, Map<String, Uint8List> digests, String stage})
      r = stagedSummarize('nodigest', chain('n', 3));
      final timing = WorkerTiming('t');
      expect((await run(r.args, cache: cache, timing: timing)).code, 0);
      expect(timing.line(), isNot(contains('replay=')));
      expect(cache.summaryRecords.length, 0);
    });
  });

  test('a part edit is seen in its library across requests', () async {
    final cache = AnalysisCache(
      maxBytes: 256 << 20,
      sessionFiles: 0,
      storeMinInputs: 0,
    );
    final files = <String, String>{
      'lib.dart':
          "part 'part.dart';\n\nint _helper() => 1;\n\nint pub() => 2;\n",
      'part.dart': "part of 'lib.dart';\n\nint usePart() => _helper();\n",
    };
    expectSame(
      await run(analyzeArgs('parts', files), cache: cache),
      await run(analyzeArgs('parts', files)),
    );
    files['part.dart'] = "part of 'lib.dart';\n\nint usePart() => 3;\n";
    final _Run fresh = await run(analyzeArgs('parts', files));
    expect(fresh.printed, contains('unused_element'));
    expectSame(await run(analyzeArgs('parts', files), cache: cache), fresh);
    // Back: the library file's diagnostics of the first version again.
    files['part.dart'] = "part of 'lib.dart';\n\nint usePart() => _helper();\n";
    expectSame(
      await run(analyzeArgs('parts', files), cache: cache),
      await run(analyzeArgs('parts', files)),
    );
  });

  // Summary sessions are off on Windows (see _summarizeInSession).
  for (final fine in [false, true]) {
    group('summary sessions (fine-grained dependencies: $fine)', () {
      AnalysisCache sessionCache() => AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: fine,
      );

      /// Runs [files] of [name] with [cache] and without, expects the two to
      /// agree (outputs included) and the stage directory to be left empty,
      /// and returns the cached run's timing line.
      Future<String> both(
        String name,
        Map<String, String> files,
        AnalysisCache cache, {
        int code = 0,
      }) async {
        final ({
          List<String> args,
          Map<String, Uint8List> digests,
          String stage,
        })
        r = stagedSummarize(name, files);
        final String dir = p.join(tmp.path, name);
        List<String?> outputs() => [
          for (final ext in ['sum', 'digest', 'unused'])
            if (File(p.join(dir, '$name.$ext')).existsSync())
              base64.encode(File(p.join(dir, '$name.$ext')).readAsBytesSync())
            else
              null,
        ];
        final timing = WorkerTiming('t');
        final _Run cached = await run(
          r.args,
          cache: cache,
          timing: timing,
          digests: r.digests,
        );
        expect(Directory(r.stage).listSync(), isEmpty);
        final List<String?> written = outputs();
        final _Run fresh = await run(r.args);
        expectSame(cached, fresh);
        expect(written, outputs());
        expect(cached.code, code, reason: cached.printed);
        return timing.line();
      }

      test('an API edit links again in the session', () async {
        final AnalysisCache cache = sessionCache();
        final Map<String, String> files = chain('s', 10);
        expect(await both('sess', files, cache), contains('session=new'));
        files['f4.dart'] = '${files['f4.dart']!}\nint added() => 1;\n';
        String line = await both('sess', files, cache);
        expect(line, contains('session=hit'));
        expect(line, contains('changed=1'));
        // An import of a new library, then its removal.
        files['f2.dart'] = "import 'f9.dart';\n${files['f2.dart']!}";
        line = await both('sess', files, cache);
        expect(line, contains('session=hit'));
        files['f2.dart'] = files['f2.dart']!.replaceFirst(
          "import 'f9.dart';\n",
          '',
        );
        expect(await both('sess', files, cache), contains('session=hit'));
        expect(cache.sessions!.length, 1);
        await cache.clear();
      });

      for (final MapEntry(key: what, value: constant)
          in _unreadConstants.entries) {
        test('links a library with $what again', () async {
          final AnalysisCache cache = sessionCache();
          final Map<String, String> files = _withUnread(constant);
          expect(await both('unread', files, cache), contains('session=new'));
          for (final name in ['e.dart', 'd.dart', 'c.dart', 'a.dart']) {
            files[name] = '${files[name]!}\nint added() => 1;\n';
            expect(await both('unread', files, cache), contains('session=hit'));
          }
          await cache.clear();
        });
      }

      test('lists as used a summary its package stopped using', () async {
        final String depSum = p.join(tmp.path, 'sdep', 'sdep.sum');
        expect(
          (await run(summarizeArgs('sdep', {'a.dart': 'int a() => 1;\n'})))
              .code,
          0,
        );
        final AnalysisCache cache = sessionCache();
        final Map<String, String> files = chain('u', 3);
        files['f0.dart'] = "import 'package:sdep/a.dart';\nint uF0() => a();\n";
        ({List<String> args, Map<String, Uint8List> digests, String stage})
        request() =>
            stagedSummarize('user', files, summaries: {'sdep': depSum});
        final String unusedOut = p.join(tmp.path, 'user', 'user.unused');
        ({List<String> args, Map<String, Uint8List> digests, String stage}) r =
            request();
        expect((await run(r.args, cache: cache, digests: r.digests)).code, 0);
        expect(File(unusedOut).readAsStringSync(), isEmpty);

        // The import goes: a new collection lists the summary as unused, the
        // session as used, and the verifying worker takes that as the same.
        files['f0.dart'] = 'int uF0() => 1;\n';
        r = request();
        final timing = WorkerTiming('t');
        expect(
          (await run(
            r.args,
            cache: cache,
            digests: r.digests,
            timing: timing,
          )).code,
          0,
        );
        expect(timing.line(), contains('session=hit'));
        expect(File(unusedOut).readAsStringSync(), isEmpty);
        expect((await run(r.args)).code, 0);
        expect(File(unusedOut).readAsStringSync(), '$depSum\n');
        await cache.clear();

        final verifying = AnalysisCache(
          maxBytes: 256 << 20,
          sessionMinFiles: 1,
          storeMinInputs: 0,
          verify: true,
          fineDependencies: fine,
        );
        files['f0.dart'] = "import 'package:sdep/a.dart';\nint uF0() => a();\n";
        r = request();
        expect(
          (await run(r.args, cache: verifying, digests: r.digests)).code,
          0,
        );
        files['f0.dart'] = 'int uF0() => 1;\n';
        r = request();
        final _Run checked = await run(
          r.args,
          cache: verifying,
          digests: r.digests,
        );
        expect(checked.code, 0, reason: checked.printed);
        await verifying.clear();
      });

      test('names no summary a link it kept read, and one none read', () async {
        for (final dep in ['kdep', 'odep']) {
          final List<String> args = summarizeArgs(dep, {
            'a.dart': 'class A {\n  int get v => 1;\n}\nA a() => A();\n',
          });
          expect((await run(args)).code, 0);
        }
        final Map<String, String> sums = {
          for (final dep in ['kdep', 'odep'])
            dep: p.join(tmp.path, dep, '$dep.sum'),
        };
        final AnalysisCache cache = sessionCache();
        // The type of f1.dart's variable takes kdep to infer, and its summary
        // does not name it.
        final files = <String, String>{
          'f0.dart': 'class F {}\n',
          'f1.dart':
              "import 'f0.dart';\nimport 'package:kdep/a.dart';\n"
              'F? f;\nfinal v = a().v;\n',
          'f2.dart': "import 'f1.dart';\nfinal w = v;\n",
        };
        final String unusedOut = p.join(tmp.path, 'keeper', 'keeper.unused');
        for (final edit in ['', 'int one() => 1;\n', 'int two() => 2;\n']) {
          files['f0.dart'] = 'class F {}\n$edit';
          final ({
            List<String> args,
            Map<String, Uint8List> digests,
            String stage,
          })
          r = stagedSummarize('keeper', files, summaries: sums);
          final timing = WorkerTiming('t');
          expect(
            (await run(
              r.args,
              cache: cache,
              digests: r.digests,
              timing: timing,
            )).code,
            0,
          );
          expect(File(unusedOut).readAsStringSync(), '${sums['odep']}\n');
          if (edit.isNotEmpty) {
            expect(timing.line(), contains('session=hit'));
            if (fine) expect(timing.line(), isNot(contains(' hits=0')));
          }
        }
        await cache.clear();
      });

      for (final seed in [1, 2]) {
        test(
          'writes after each edit what a new link does (seed $seed)',
          () async {
            final AnalysisCache cache = sessionCache();
            final random = Random(seed);
            final files = <String, String>{
              for (final MapEntry(:key, :value) in apiEditVariants.entries)
                key: value[0],
            };
            final name = 'edits$seed';
            await both(name, files, cache);
            final List<String> names = apiEditVariants.keys.toList();
            for (var step = 0; step < 25; step++) {
              final String file = names[random.nextInt(names.length)];
              final List<String> variants = apiEditVariants[file]!;
              files[file] = variants[random.nextInt(variants.length)];
              printOnFailure('step $step\n$file: ${files[file]}');
              await both(name, files, cache);
            }
            await cache.clear();
          },
        );
      }

      test('a directive that reads off the tree fails and drops it', () async {
        final AnalysisCache cache = sessionCache();
        final Map<String, String> files = chain('g', 4);
        await both('guard', files, cache);
        files['f1.dart'] = "import 'file:///etc/hosts';\n${files['f1.dart']!}";
        await both('guard', files, cache, code: 1);
        expect(cache.sessions!.length, 0);
        expect(cache.sessions!.dirsForTesting, isEmpty);
        files['f1.dart'] = files['f1.dart']!.replaceFirst(
          "import 'file:///etc/hosts';\n",
          'int more() => 2;\n',
        );
        expect(await both('guard', files, cache), contains('session=new'));
        await cache.clear();
      });

      test('another input set opens a new one', () async {
        final AnalysisCache cache = sessionCache();
        final Map<String, String> files = chain('o', 4);
        await both('other', files, cache);
        files['extra.dart'] = 'int extra() => 1;\n';
        final String line = await both('other', files, cache);
        expect(line, contains('reopen='));
        expect(line, contains('session=new'));
        await cache.clear();
      });

      test('a package under the threshold keeps none', () async {
        final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
        final String line = await both('small', chain('m', 4), cache);
        expect(line, isNot(contains('session=')));
        expect(cache.sessions!.length, 0);
      });

      test(
        'a small package summarize leaves zero temp dirs and lock FDs',
        () async {
          final Directory sessionTmp = tmp.createTempSync('small_session_tmp');
          final cache = AnalysisCache(
            maxBytes: 256 << 20,
            storeMinInputs: 0,
            sessionTempDir: sessionTmp.path,
          );
          addTearDown(cache.clear);
          final Set<String> fdsBefore = _openLockFds(sessionTmp.path);
          final String line = await both('small_clean', chain('m', 4), cache);
          expect(line, isNot(contains('session=')));
          expect(cache.sessions!.length, 0);
          expect(cache.sessions!.dirsForTesting, isEmpty);
          final analyzeRoot = Directory(
            p.join(sessionTmp.path, 'rules_dart_analyze'),
          );
          expect(analyzeRoot.existsSync(), isFalse);
          expect(_openLockFds(sessionTmp.path), equals(fdsBefore));
        },
      );
    }, testOn: '!windows');

    group('disk tier', () {
      test('keeps entries for a new store, and drops a corrupt one', () async {
        final String dir = p.join(tmp.path, 'disk-roundtrip');
        final first = AnalysisByteCache(
          maxBytes: 1 << 20,
          disk: DiskTier(dir, maxBytes: 1 << 20),
        );
        first.put('a/key', Uint8List.fromList([1, 2, 3]));
        await first.disk!.flush();
        final second = AnalysisByteCache(
          maxBytes: 1 << 20,
          disk: DiskTier(dir, maxBytes: 1 << 20),
        );
        expect(second.get('a/key'), [1, 2, 3]);
        expect(second.get('other'), isNull);

        final List<File> files = [
          for (final FileSystemEntity e in Directory(
            dir,
          ).listSync(recursive: true))
            if (e is File) e,
        ];
        expect(files, hasLength(1));
        final Uint8List bytes = files.single.readAsBytesSync();
        files.single.writeAsBytesSync([
          ...bytes.sublist(0, bytes.length - 3),
          9,
          9,
          9,
        ]);
        final third = AnalysisByteCache(
          maxBytes: 1 << 20,
          disk: DiskTier(dir, maxBytes: 1 << 20),
        );
        expect(third.get('a/key'), isNull);
        expect(files.single.existsSync(), isFalse);
      });

      test('finds a changed byte anywhere, a cut, a longer and an empty file, '
          'and a file of an earlier version', () async {
        final String dir = p.join(tmp.path, 'disk-damage');
        DiskTier open() => DiskTier(dir, maxBytes: 1 << 20);
        for (final length in [0, 1, 7, 8, 9, 61]) {
          final key = 'k$length';
          final value = Uint8List.fromList([
            for (var i = 0; i < length; i++) i * 37 + 1,
          ]);
          Future<void> write() async {
            final DiskTier disk = open()..put(key, value);
            await disk.flush();
          }

          await write();
          final File file = Directory(dir)
              .listSync(recursive: true)
              .whereType<File>()
              .single;
          final Uint8List good = file.readAsBytesSync();
          final damaged = <String, List<int>>{
            for (var at = 0; at < good.length; at++)
              for (final bit in [0, 7])
                'bit $bit of byte $at': Uint8List.fromList(good)
                  ..[at] ^= 1 << bit,
            for (var cut = 0; cut < good.length; cut++)
              'the first $cut bytes': good.sublist(0, cut),
            if (good.length >= 32)
              'the top bits of three bytes': Uint8List.fromList(good)
                ..[23] ^= 0x80
                ..[27] ^= 0x80
                ..[31] ^= 0x80,
            'a byte more': [...good, 0],
            'eight more': [...good, 0, 0, 0, 0, 0, 0, 0, 0],
            'only zeros': Uint8List(good.length),
            for (var at = 0; at + 8 <= good.length; at += 8)
              'eight zeros at $at': Uint8List.fromList(good)
                ..fillRange(at, at + 8, 0),
            'an earlier version': [...sha256.convert(value).bytes, ...value],
          };
          for (final MapEntry(key: what, value: bytes) in damaged.entries) {
            file.writeAsBytesSync(bytes);
            expect(open().get(key), isNull, reason: '$length: $what');
            expect(file.existsSync(), isFalse, reason: '$length: $what');
          }
          await write();
          expect(file.readAsBytesSync(), good);
          expect(open().get(key), value);
          file.deleteSync();
        }
      });

      group('xxh64', () {
        // The bytes xxHash's own check is made of.
        final bytes = Uint8List(222);
        var next = 0x9e3779b1;
        for (var i = 0; i < bytes.length; i++) {
          bytes[i] = next >>> 56;
          next *= 0x9e3779b1 << 32 | 0x85ebca8d;
        }

        test('gives the published values', () {
          for (final (int length, int seed, int high, int low) in [
            (0, 0, 0xef46db37, 0x51d8e999),
            (0, 0x9e3779b1, 0xac75fda2, 0x929b17ef),
            (1, 0, 0xe934a84a, 0xdb052768),
            (1, 0x9e3779b1, 0x50146076, 0x43a9b4c3),
            (4, 0, 0x9136a0dc, 0xa57457ee),
            (14, 0, 0x8282dcc4, 0x994e35c8),
            (14, 0x9e3779b1, 0xc3bd6bf6, 0x3deb6df0),
            (222, 0, 0xb641ae8c, 0xb691c174),
            (222, 0x9e3779b1, 0x20cb8ab7, 0xae10c14a),
          ]) {
            final value = Uint8List.sublistView(bytes, 0, length);
            expect(
              xxh64(value, seed: seed),
              high << 32 | low,
              reason: '$length $seed',
            );
          }
        });

        test('gives the same wherever the bytes begin', () {
          for (var from = 1; from < 8; from++) {
            final moved = Uint8List(bytes.length + from)..setAll(from, bytes);
            expect(xxh64(Uint8List.sublistView(moved, from)), xxh64(bytes));
          }
        });

        test('finds the top bits of three bytes, four apart', () {
          final random = Random(1);
          for (var round = 0; round < 1000; round++) {
            final value = Uint8List.fromList([
              for (var i = 0; i < 64; i++) random.nextInt(256),
            ]);
            final int sum = xxh64(value);
            final int from = 3 + random.nextInt(52);
            for (final int at in [from, from + 4, from + 8]) {
              value[at] ^= 0x80;
            }
            expect(xxh64(value), isNot(sum), reason: 'round $round');
          }
        });

        test('finds a line that is stuck for some bytes', () {
          final Uint8List text = utf8.encode(
            '{"path":"package:app/src/a.dart","offset":1234,"message":"unused"}',
          );
          final int sum = xxh64(text);
          for (final step in [1, 2, 4, 8, 16]) {
            for (var bit = 0; bit < 8; bit++) {
              for (var from = 0; from < text.length; from++) {
                final damaged = Uint8List.fromList(text);
                for (var at = from; at < text.length; at += step) {
                  damaged[at] ^= 1 << bit;
                  if (xxh64(damaged) == sum) {
                    fail('bit $bit from $from to $at, $step apart');
                  }
                }
              }
            }
          }
        });
      });

      test('does not take the value of another entry', () async {
        final String dir = p.join(tmp.path, 'disk-swapped');
        final disk = DiskTier(dir, maxBytes: 1 << 20)
          ..put('one', Uint8List.fromList([1, 2, 3]));
        await disk.flush();
        List<File> files() => [
          ...Directory(dir).listSync(recursive: true).whereType<File>(),
        ];
        final File one = files().single;
        disk.put('two', Uint8List.fromList([4, 5, 6]));
        await disk.flush();
        final File two = files().singleWhere((f) => f.path != one.path);
        two.writeAsBytesSync(one.readAsBytesSync());
        expect(disk.get('two'), isNull);
        expect(disk.get('one'), [1, 2, 3]);
      });

      test('trims the least recently written entries', () async {
        final String dir = p.join(tmp.path, 'disk-trim');
        final disk = DiskTier(dir, maxBytes: 1000);
        for (var i = 0; i < 10; i++) {
          disk.put('k$i', Uint8List(100));
        }
        await disk.flush();
        // Reopening trims to 80 % of the budget.
        DiskTier(dir, maxBytes: 1000);
        var total = 0;
        for (final FileSystemEntity e in Directory(
          dir,
        ).listSync(recursive: true)) {
          if (e is File) total += e.lengthSync();
        }
        expect(total, lessThanOrEqualTo(800));
      });

      test('takes its flags', () {
        final String dir = p.join(tmp.path, 'disk-flags');
        final args = ['--analysis-cache-dir=$dir', '--analysis-cache-dir-mb=8'];
        expect(takeAnalysisCacheFlags(args)!.store.disk!.maxBytes, 8 << 20);
        expect(args, isEmpty);

        final String execCwd = p.join(tmp.path, 'ob-exec', 'execroot', '_main');
        expect(
          takeAnalysisCacheFlags([
            '--analysis-cache-dir=rules_dart_analysis_cache',
          ], currentDirectory: execCwd)!.store.disk!.dir,
          p.join(tmp.path, 'ob-exec', 'rules_dart_analysis_cache'),
        );

        final String sandboxWorkerCwd = p.join(
          tmp.path,
          'ob-worker',
          'bazel-workers',
          'worker-1-DartAnalyze',
          '_main',
        );
        expect(
          takeAnalysisCacheFlags([
            '--analysis-cache-dir=rules_dart_analysis_cache',
          ], currentDirectory: sandboxWorkerCwd)!.store.disk!.dir,
          p.join(tmp.path, 'ob-worker', 'rules_dart_analysis_cache'),
        );

        final String linuxSandboxCwd = p.join(
          tmp.path,
          'ob-sandbox',
          'sandbox',
          'linux-sandbox',
          '1',
          'execroot',
          '_main',
        );
        expect(
          takeAnalysisCacheFlags([
            '--analysis-cache-dir=rules_dart_analysis_cache',
          ], currentDirectory: linuxSandboxCwd)!.store.disk!.dir,
          p.join(tmp.path, 'ob-sandbox', 'rules_dart_analysis_cache'),
        );

        expect(
          takeAnalysisCacheFlags([
            '--analysis-cache-dir=rules_dart_analysis_cache',
            '--analysis-cache-dir=',
          ], currentDirectory: execCwd)!.store.disk,
          isNull,
        );
        expect(
          takeAnalysisCacheFlags([
            '--analysis-cache-dir=',
          ], currentDirectory: p.join(tmp.path, 'not-bazel'))!.store.disk,
          isNull,
        );
        expect(
          takeAnalysisCacheFlags([
            '--analysis-cache-mb=0',
            '--analysis-cache-dir=rules_dart_analysis_cache',
          ], currentDirectory: execCwd),
          isNull,
        );

        for (final bad in ['.', '..', '../escape', 'a/../../escape']) {
          expect(
            () => takeAnalysisCacheFlags([
              '--analysis-cache-dir=$bad',
            ], currentDirectory: execCwd),
            throwsFormatException,
          );
        }
        expect(
          () => takeAnalysisCacheFlags([
            '--analysis-cache-dir=relative',
          ], currentDirectory: p.join(tmp.path, 'not-bazel')),
          throwsFormatException,
        );
        expect(
          () => takeAnalysisCacheFlags([
            '--analysis-cache-dir=$dir',
            '--analysis-cache-dir-mb=0',
          ]),
          throwsFormatException,
        );
      });

      test('resolves POSIX and Windows cache paths against output base', () {
        final posix = p.Context(style: p.Style.posix);
        const posixExec = '/var/bazel/ob1/execroot/_main';
        const posixWorker =
            '/var/bazel/ob1/bazel-workers/worker-7-DartAnalyze/_main';
        const posixSandbox =
            '/var/bazel/ob1/sandbox/linux-sandbox/3/execroot/_main';

        expect(
          resolveAnalysisCacheDir(
            '/abs/cache/',
            currentDirectory: '/tmp/elsewhere',
            pathContext: posix,
          ),
          '/abs/cache',
        );
        for (final cwd in [posixExec, posixWorker, posixSandbox]) {
          expect(
            resolveAnalysisCacheDir(
              'rules_dart_analysis_cache',
              currentDirectory: cwd,
              pathContext: posix,
            ),
            '/var/bazel/ob1/rules_dart_analysis_cache',
          );
          expect(
            resolveAnalysisCacheDir(
              './sub/../rules_dart_analysis_cache/',
              currentDirectory: cwd,
              pathContext: posix,
            ),
            '/var/bazel/ob1/rules_dart_analysis_cache',
          );
        }
        for (final bad in [
          '',
          '.',
          './',
          'a/..',
          '..',
          '../out',
          'a/../../out',
        ]) {
          expect(
            () => resolveAnalysisCacheDir(
              bad,
              currentDirectory: posixExec,
              pathContext: posix,
            ),
            throwsFormatException,
          );
        }
        for (final badCwd in [
          '/tmp/not-bazel',
          '/var/bazel/ob1/execroot',
          '/home/user/sandbox/proj',
          '/tmp/execroot/some_dir/subdir',
          '/tmp/bazel-workers/worker-1-DartAnalyze/_main/subdir',
          '/tmp/bazel-workers/ob/other',
          '/tmp/sandbox/linux-sandbox/1/execroot/_main/subdir',
          'relative/execroot/_main',
        ]) {
          expect(
            () => resolveAnalysisCacheDir(
              'rules_dart_analysis_cache',
              currentDirectory: badCwd,
              pathContext: posix,
            ),
            throwsFormatException,
          );
        }
        for (final (String cwd, String expected) in [
          (
            '/home/dev/sandbox/ob/execroot/_main',
            '/home/dev/sandbox/ob/rules_dart_analysis_cache',
          ),
          (
            '/home/dev/sandbox/sub/ob/execroot/_main',
            '/home/dev/sandbox/sub/ob/rules_dart_analysis_cache',
          ),
          (
            '/tmp/execroot/ob/execroot/_main',
            '/tmp/execroot/ob/rules_dart_analysis_cache',
          ),
          (
            '/tmp/bazel-workers/ob/bazel-workers/worker-1-DartAnalyze/_main',
            '/tmp/bazel-workers/ob/rules_dart_analysis_cache',
          ),
          (
            '/tmp/bazel-workers/execroot/_main',
            '/tmp/bazel-workers/rules_dart_analysis_cache',
          ),
          (
            '/tmp/sandbox/ob/sandbox/linux-sandbox/4/execroot/_main',
            '/tmp/sandbox/ob/rules_dart_analysis_cache',
          ),
        ]) {
          expect(
            resolveAnalysisCacheDir(
              'rules_dart_analysis_cache',
              currentDirectory: cwd,
              pathContext: posix,
            ),
            expected,
          );
        }

        final windows = p.Context(style: p.Style.windows);
        const winExec = r'D:\a\_temp\ob\execroot\_main';
        const winWorker =
            r'D:\a\_temp\ob\bazel-workers\worker-1-DartAnalyze\_main';
        const winSandbox =
            r'D:\a\_temp\ob\sandbox\windows-sandbox\2\execroot\_main';

        expect(
          resolveAnalysisCacheDir(
            r'C:\abs\cache\',
            currentDirectory: r'C:\elsewhere',
            pathContext: windows,
          ),
          r'C:\abs\cache',
        );
        for (final cwd in [winExec, winWorker, winSandbox]) {
          expect(
            resolveAnalysisCacheDir(
              'rules_dart_analysis_cache',
              currentDirectory: cwd,
              pathContext: windows,
            ),
            r'D:\a\_temp\ob\rules_dart_analysis_cache',
          );
          expect(
            resolveAnalysisCacheDir(
              'cache/a/../dart/',
              currentDirectory: cwd,
              pathContext: windows,
            ),
            r'D:\a\_temp\ob\cache\dart',
          );
        }
        for (final bad in ['', '.', '..', '../out', 'C:rel', r'\root_rel']) {
          expect(
            () => resolveAnalysisCacheDir(
              bad,
              currentDirectory: winExec,
              pathContext: windows,
            ),
            throwsFormatException,
          );
        }
        for (final badCwd in [
          r'D:\not-bazel',
          r'D:\execroot\some_dir\subdir',
          r'D:\bazel-workers\ob\other',
          r'D:\sandbox\windows-sandbox\1\execroot\_main\subdir',
        ]) {
          expect(
            () => resolveAnalysisCacheDir(
              'rules_dart_analysis_cache',
              currentDirectory: badCwd,
              pathContext: windows,
            ),
            throwsFormatException,
          );
        }
        for (final (String cwd, String expected) in [
          (
            r'D:\sandbox\ob\execroot\_main',
            r'D:\sandbox\ob\rules_dart_analysis_cache',
          ),
          (
            r'D:\sandbox\sub\ob\execroot\_main',
            r'D:\sandbox\sub\ob\rules_dart_analysis_cache',
          ),
          (
            r'D:\execroot\ob\execroot\_main',
            r'D:\execroot\ob\rules_dart_analysis_cache',
          ),
          (
            r'D:\bazel-workers\ob\bazel-workers\worker-1-DartAnalyze\_main',
            r'D:\bazel-workers\ob\rules_dart_analysis_cache',
          ),
          (
            r'D:\bazel-workers\execroot\_main',
            r'D:\bazel-workers\rules_dart_analysis_cache',
          ),
          (
            r'D:\sandbox\ob\sandbox\windows-sandbox\2\execroot\_main',
            r'D:\sandbox\ob\rules_dart_analysis_cache',
          ),
        ]) {
          expect(
            resolveAnalysisCacheDir(
              'rules_dart_analysis_cache',
              currentDirectory: cwd,
              pathContext: windows,
            ),
            expected,
          );
        }
      });

      test('a new worker reads an earlier analysis from disk', () async {
        final String dir = p.join(tmp.path, 'disk-analysis');
        final List<String> args = analyzeArgs('ondisk', chain('d', 10));
        AnalysisCache worker() => AnalysisCache(
          maxBytes: 256 << 20,
          storeMinInputs: 0,
          disk: DiskTier(dir, maxBytes: 64 << 20),
        );
        final _Run fresh = await run(args);
        final AnalysisCache first = worker();
        expectSame(await run(args, cache: first), fresh);
        await first.store.disk!.flush();
        final timing = WorkerTiming('t');
        expectSame(await run(args, cache: worker(), timing: timing), fresh);
        expect(timing.line(), contains('puts=0'));
      });

      test(
        'a new worker with every stored entry damaged finds the same',
        () async {
          final List<String> args = analyzeArgs('damaged', chain('e', 10));
          final _Run fresh = await run(args);
          for (final cut in [false, true]) {
            final String dir = p.join(tmp.path, 'disk-damaged-$cut');
            AnalysisCache worker() => AnalysisCache(
              maxBytes: 256 << 20,
              storeMinInputs: 0,
              disk: DiskTier(dir, maxBytes: 64 << 20),
            );
            final AnalysisCache first = worker();
            expectSame(await run(args, cache: first), fresh);
            await first.store.disk!.flush();
            final List<File> files = [
              ...Directory(dir).listSync(recursive: true).whereType<File>(),
            ];
            expect(files.length, greaterThan(10));
            for (final file in files) {
              final Uint8List bytes = file.readAsBytesSync();
              bytes[bytes.length ~/ 2] ^= 4;
              file.writeAsBytesSync(
                cut ? bytes.sublist(0, bytes.length ~/ 2) : bytes,
              );
            }
            final timing = WorkerTiming('t');
            final AnalysisCache second = worker();
            expectSame(await run(args, cache: second, timing: timing), fresh);
            expect(timing.line(), contains('hits=0'));
            await second.store.disk!.flush();
          }
        },
      );

      test(
        'a new worker sees an edited constant of any form of class',
        () async {
          for (final (int i, ConstantShape shape) in constantShapes.indexed) {
            final String dir = p.join(tmp.path, 'disk-constant$i');
            AnalysisCache worker() => AnalysisCache(
              maxBytes: 256 << 20,
              storeMinInputs: 0,
              disk: DiskTier(dir, maxBytes: 64 << 20),
            );
            final printed = <String>[];
            for (final type in ['K', 'I', 'K']) {
              final List<String> args = analyzeArgs('constant_own$i', {
                'c.dart': constantLibrary(shape, type),
                ...constantUsers(shape),
              });
              final AnalysisCache cache = worker();
              final _Run cached = await run(args, cache: cache);
              final _Run fresh = await run(args);
              expectSame(cached, fresh);
              await cache.store.disk!.flush();
              printed.add(fresh.printed);
            }
            // The edit is one every user sees.
            for (final String user in constantReports(shape)) {
              expect(
                printed[0],
                isNot(contains(errorIn(user))),
                reason: '$shape',
              );
              expect(printed[1], contains(errorIn(user)), reason: '$shape');
            }
          }
        },
      );

      test(
        'a new worker sees a finding where a constant of another file moved it',
        () async {
          for (final (int i, String declaration) in misplacedClasses.indexed) {
            final String dir = p.join(tmp.path, 'disk-misplaced-$i');
            for (final below in [0, 60, 90, 0]) {
              final List<String> args = analyzeArgs(
                'misplaced_$i',
                misplacedConstant(declaration, below: below),
              );
              final cache = AnalysisCache(
                maxBytes: 256 << 20,
                storeMinInputs: 0,
                disk: DiskTier(dir, maxBytes: 64 << 20),
              );
              final _Run cached = await run(args, cache: cache);
              expectSame(cached, await run(args));
              expect(cached.code, below == 0 ? 0 : 1, reason: cached.printed);
              await cache.store.disk!.flush();
            }
          }
        },
      );

      test('a parsed unit an earlier version stored is not read', () {
        final store = AnalysisByteCache(maxBytes: 1 << 20)
          ..put('k.unlinked2', Uint8List(1));
        expect(SaltedByteStore(store, 's').get('k.unlinked2'), isNull);
      });

      test('relative --analysis-cache-dir persists across unsandboxed and sandboxed worker CWDs with --verify-analysis-cache', () async {
        final String ob = p.join(tmp.path, 'ob-relative');
        final String execCwd = p.join(ob, 'execroot', '_main');
        final String workerCwd = p.join(
          ob,
          'bazel-workers',
          'worker-2-DartAnalyze',
          '_main',
        );
        final List<String> args = analyzeArgs('rel-disk', chain('r', 10));
        final _Run fresh = await run(args);

        final AnalysisCache first = takeAnalysisCacheFlags([
          '--analysis-cache-dir=rules_dart_analysis_cache',
          '--analysis-store-min-inputs=0',
          '--verify-analysis-cache',
        ], currentDirectory: execCwd)!;
        final firstTiming = WorkerTiming('t');
        expectSame(await run(args, cache: first, timing: firstTiming), fresh);
        expect(firstTiming.line(), contains('verify=same'));
        await first.store.disk!.flush();
        expect(
          Directory(p.join(ob, 'rules_dart_analysis_cache')).existsSync(),
          isTrue,
        );

        final AnalysisCache second = takeAnalysisCacheFlags([
          '--analysis-cache-dir=rules_dart_analysis_cache',
          '--analysis-store-min-inputs=0',
          '--verify-analysis-cache',
        ], currentDirectory: workerCwd)!;
        final secondTiming = WorkerTiming('t');
        expectSame(await run(args, cache: second, timing: secondTiming), fresh);
        expect(secondTiming.line(), contains('puts=0'));
        expect(secondTiming.line(), contains('verify=same'));
      });

      test('requestSalt matches across worker respawns and sandbox execroots', () {
        const ob = '/var/bazel/ob1';
        const execRoot = '$ob/execroot/_main';
        const worker1Root = '$ob/bazel-workers/worker-1-DartAnalyze/_main';
        const worker2Root = '$ob/bazel-workers/worker-2-DartAnalyze/_main';
        const sandboxRoot = '$ob/sandbox/linux-sandbox/4/execroot/_main';

        final pkgConfig = File(p.join(tmp.path, 'salt_pkg_config.json'))
          ..writeAsStringSync('{"configVersion":2,"packages":[]}');
        final sdkSumDigest = Uint8List.fromList([1, 2, 3, 4]);
        final depSumDigest = Uint8List.fromList([5, 6, 7, 8]);

        String saltFor(
          String root, {
          String? differentSuffix,
          Uint8List? depDigest,
        }) {
          final sdkSumPath = '$root/external/rules_dart+/sdk.sum';
          final depSumPath =
              '$root/bazel-out/k8-fastbuild/bin/${differentSuffix ?? 'a.sum'}';
          final posix = p.Context(style: p.Style.posix);
          return requestSalt(
            sdkPath: '$root/external/rules_dart+/dart-sdk',
            sdkSummaryPath: sdkSumPath,
            summaryPaths: [depSumPath],
            packageConfigPath: pkgConfig.path,
            inputDigests: {
              posix.normalize(sdkSumPath): sdkSumDigest,
              posix.normalize(depSumPath): depDigest ?? depSumDigest,
            },
            summaryDigests: !Platform.isWindows,
            pathContext: posix,
          );
        }

        final String execSalt = saltFor(execRoot);
        expect(saltFor(worker1Root), execSalt);
        expect(saltFor(worker2Root), execSalt);
        expect(saltFor(sandboxRoot), execSalt);
        expect(saltFor(worker2Root, differentSuffix: 'b.sum'), isNot(execSalt));
        if (!Platform.isWindows) {
          expect(
            saltFor(worker2Root, depDigest: Uint8List.fromList([9, 9, 9, 9])),
            isNot(execSalt),
          );
        }
      });

      test('DiskTier skips .tmp files and tolerates vanished or unwritable dirs', () async {
        // An existing regular file at the cache dir path cannot be created as a
        // directory: DiskTier disables itself cleanly instead of throwing.
        final blocker = File(p.join(tmp.path, 'cache-blocker'))
          ..writeAsStringSync('not a dir');
        final disabledTier = DiskTier(blocker.path, maxBytes: 4096);
        expect(disabledTier.disabled, isTrue);
        disabledTier.put('k1', Uint8List.fromList([1, 2, 3]));
        expect(disabledTier.get('k1'), isNull);
        await disabledTier.flush();

        // In a real cache dir, concurrent `.tmp` files are preserved by _trim()
        // and write failures on read-only subdirectories never surface async errors.
        final String trimDir = p.join(tmp.path, 'disk-trim-tmp');
        final tier = DiskTier(trimDir, maxBytes: 200);
        final activeTmp = File(p.join(trimDir, 'ab', 'abcdef.999.tmp'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(Uint8List(400));
        // Writing enough bytes triggers _trim() inside _write().
        tier.put('key-a', Uint8List.fromList(List<int>.filled(60, 1)));
        tier.put('key-b', Uint8List.fromList(List<int>.filled(60, 2)));
        await tier.flush();
        expect(activeTmp.existsSync(), isTrue);

        if (!Platform.isWindows) {
          final roSubdir = Directory(p.join(trimDir, 'ro'))
            ..createSync(recursive: true);
          Process.runSync('chmod', ['0555', roSubdir.path]);
          addTearDown(() => Process.runSync('chmod', ['0755', roSubdir.path]));
          final roTier = DiskTier(
            p.join(roSubdir.path, 'nested'),
            maxBytes: 1024,
          );
          expect(roTier.disabled, isTrue);
          roTier.put('ro-key', Uint8List.fromList([7, 8, 9]));
          await roTier.flush();
        }
      });
    });
  }

  group('store min inputs gate', () {
    test('default threshold skips store below 16 non-summary inputs even with many summaries, and enables at 16', () async {
      expect(
        (await run(
          summarizeArgs('gate_dep', {'d.dart': 'int gateDep() => 1;\n'}),
        )).code,
        0,
      );
      final String depSum = p.join(tmp.path, 'gate_dep', 'gate_dep.sum');

      ({List<String> args, Map<String, Uint8List> digests}) buildAnalyze(
        String name,
        int fileCount, {
        int extraSums = 0,
      }) {
        final List<String> args = analyzeArgs(
          name,
          chain('g', fileCount),
          summaries: [depSum],
          deps: ['gate_dep'],
        );
        final String dir = p.join(tmp.path, name);
        final inputPaths = <String>[
          sdkSummary.path,
          depSum,
          p.join(dir, 'analysis_options.yaml'),
          p.join(dir, '.dart_tool', 'package_config.json'),
          for (var i = 0; i < fileCount; i++) p.join(dir, 'lib', 'f$i.dart'),
        ];
        final digests = <String, Uint8List>{
          for (final String path in inputPaths)
            p.normalize(path): Uint8List.fromList(
              sha256.convert(File(path).readAsBytesSync()).bytes,
            ),
          for (var i = 0; i < extraSums; i++)
            p.normalize(p.join(tmp.path, 'gate_extra_$i.sum')): Uint8List(32),
        };
        return (args: args, digests: digests);
      }

      // 13 .dart + analysis_options.yaml + package_config.json = 15 non-.sum
      // inputs, plus 26 .sum entries (> 40 total inputs): bypassed by default.
      final ({List<String> args, Map<String, Uint8List> digests}) below =
          buildAnalyze('gate_below', 13, extraSums: 24);
      final _Run belowFresh = await run(below.args);
      final cache = AnalysisCache(maxBytes: 256 << 20);
      final belowTiming = WorkerTiming('t');
      expectSame(
        await run(
          below.args,
          cache: cache,
          timing: belowTiming,
          digests: below.digests,
        ),
        belowFresh,
      );
      expect(cache.store.length, 0);
      expect(belowTiming.line(), isNot(contains('puts=')));
      expect(belowTiming.line(), isNot(contains('hits=')));

      // --verify-analysis-cache also passes on a gated-out request.
      final verifyBelow = AnalysisCache(maxBytes: 256 << 20, verify: true);
      final verifyBelowTiming = WorkerTiming('t');
      final _Run verifiedBelow = await run(
        below.args,
        cache: verifyBelow,
        timing: verifyBelowTiming,
        digests: below.digests,
      );
      expect(verifiedBelow.code, 0, reason: verifiedBelow.printed);
      expect(verifyBelowTiming.line(), contains('verify=same'));
      expect(verifyBelow.store.length, 0);

      // 14 .dart + analysis_options.yaml + package_config.json = 16 non-.sum
      // inputs: reaches threshold and uses the store normally.
      final ({List<String> args, Map<String, Uint8List> digests}) atBar =
          buildAnalyze('gate_at_16', 14);
      final _Run atBarFresh = await run(atBar.args);
      final firstTiming = WorkerTiming('t');
      expectSame(
        await run(
          atBar.args,
          cache: cache,
          timing: firstTiming,
          digests: atBar.digests,
        ),
        atBarFresh,
      );
      expect(cache.store.length, greaterThan(0));
      expect(firstTiming.line(), contains('puts='));

      final secondTiming = WorkerTiming('t');
      expectSame(
        await run(
          atBar.args,
          cache: cache,
          timing: secondTiming,
          digests: atBar.digests,
        ),
        atBarFresh,
      );
      expect(secondTiming.line(), contains('puts=0'));
      expect(secondTiming.line(), isNot(contains('hits=0')));

      final verifyAt = AnalysisCache(maxBytes: 256 << 20, verify: true);
      final verifyAtTiming = WorkerTiming('t');
      final _Run verifiedAt = await run(
        atBar.args,
        cache: verifyAt,
        timing: verifyAtTiming,
        digests: atBar.digests,
      );
      expect(verifiedAt.code, 0, reason: verifiedAt.printed);
      expect(verifyAtTiming.line(), contains('verify=same'));
      expect(verifyAt.store.length, greaterThan(0));
    });

    test('--analysis-store-min-inputs=0 uses store for 1-2 file requests while default skips small summarize', () async {
      final ({List<String> args, Map<String, Uint8List> digests, String stage})
      sumReq = stagedSummarize('gate_sum_small', chain('gs', 2));
      final Map<String, Uint8List> manySumDigests = {
        ...sumReq.digests,
        for (var i = 0; i < 25; i++)
          p.normalize(p.join(tmp.path, 'gate_sum_extra_$i.sum')): Uint8List(32),
      };
      final _Run sumFresh = await run(sumReq.args);

      final defaultCache = AnalysisCache(maxBytes: 256 << 20);
      final defaultTiming = WorkerTiming('t');
      expectSame(
        await run(
          sumReq.args,
          cache: defaultCache,
          timing: defaultTiming,
          digests: manySumDigests,
        ),
        sumFresh,
      );
      expect(defaultCache.store.length, 0);
      expect(defaultCache.summaryRecords.length, 0);
      expect(defaultTiming.line(), isNot(contains('replay=')));
      expect(defaultTiming.line(), isNot(contains('memo=')));

      final AnalysisCache zeroMinCache = takeAnalysisCacheFlags([
        '--analysis-store-min-inputs=0',
        '--verify-analysis-cache',
      ])!;
      final sumTiming1 = WorkerTiming('t');
      expectSame(
        await run(
          sumReq.args,
          cache: zeroMinCache,
          timing: sumTiming1,
          digests: manySumDigests,
        ),
        sumFresh,
      );
      expect(zeroMinCache.store.length, greaterThan(0));
      expect(zeroMinCache.summaryRecords.length, 1);
      expect(sumTiming1.line(), contains('verify=same'));

      final sumTiming2 = WorkerTiming('t');
      expectSame(
        await run(
          sumReq.args,
          cache: zeroMinCache,
          timing: sumTiming2,
          digests: manySumDigests,
        ),
        sumFresh,
      );
      expect(sumTiming2.line(), contains('verify=same'));
      expect(sumTiming2.line(), contains('replay=hit'));

      // Also verify 1-file analyze with --analysis-store-min-inputs=0.
      final List<String> smallAnalyze = analyzeArgs(
        'gate_analyze_one',
        chain('go', 1),
      );
      final String oneDir = p.join(tmp.path, 'gate_analyze_one');
      final Map<String, Uint8List> oneDigests = {
        for (final String path in [
          sdkSummary.path,
          p.join(oneDir, 'analysis_options.yaml'),
          p.join(oneDir, '.dart_tool', 'package_config.json'),
          p.join(oneDir, 'lib', 'f0.dart'),
        ])
          p.normalize(path): Uint8List.fromList(
            sha256.convert(File(path).readAsBytesSync()).bytes,
          ),
      };
      final _Run oneFresh = await run(smallAnalyze);
      final oneTiming1 = WorkerTiming('t');
      expectSame(
        await run(
          smallAnalyze,
          cache: zeroMinCache,
          timing: oneTiming1,
          digests: oneDigests,
        ),
        oneFresh,
      );
      expect(oneTiming1.line(), contains('verify=same'));
      final oneTiming2 = WorkerTiming('t');
      expectSame(
        await run(
          smallAnalyze,
          cache: zeroMinCache,
          timing: oneTiming2,
          digests: oneDigests,
        ),
        oneFresh,
      );
      expect(oneTiming2.line(), contains('puts=0'));
      expect(oneTiming2.line(), contains('verify=same'));
    });

    test('defaultAnalysisCacheMb is 512 and SummaryRecords caps at 128 MB', () {
      expect(defaultAnalysisCacheMb, 512);
      final bigCache = AnalysisCache(maxBytes: 3072 << 20);
      expect(bigCache.summaryRecords.maxBytes, 128 << 20);
      final smallCache = AnalysisCache(maxBytes: 64 << 20);
      expect(smallCache.summaryRecords.maxBytes, 16 << 20);
    });

    test(
      'takeAnalysisMaxRssMb parses CLI flag, env fallback, and validates',
      () {
        final args = ['--analysis-max-rss-mb=2560', '--other'];
        expect(
          takeAnalysisMaxRssMb(
            args,
            environment: const {'RULES_DART_ANALYSIS_MAX_RSS_MB': '1024'},
          ),
          2560,
        );
        expect(args, ['--other']);
        expect(
          takeAnalysisMaxRssMb([], environment: const {}),
          defaultAnalysisMaxRssMb,
        );
        expect(
          takeAnalysisMaxRssMb(
            [],
            environment: const {'RULES_DART_ANALYSIS_MAX_RSS_MB': '2560'},
          ),
          2560,
        );
        expect(
          takeAnalysisMaxRssMb(
            [],
            environment: const {'RULES_DART_ANALYSIS_MAX_RSS_MB': 'bad'},
          ),
          defaultAnalysisMaxRssMb,
        );
        expect(
          takeAnalysisMaxRssMb(
            [],
            environment: const {'RULES_DART_ANALYSIS_MAX_RSS_MB': '-5'},
          ),
          defaultAnalysisMaxRssMb,
        );
        expect(
          takeAnalysisMaxRssMb(
            ['--analysis-max-rss-mb=0'],
            environment: const {'RULES_DART_ANALYSIS_MAX_RSS_MB': '2560'},
          ),
          0,
        );
        expect(
          () => takeAnalysisMaxRssMb(['--analysis-max-rss-mb=-1']),
          throwsFormatException,
        );
        expect(
          () => takeAnalysisMaxRssMb(['--analysis-max-rss-mb=abc']),
          throwsFormatException,
        );
      },
    );

    test('DiskTier hot/cold split bounds RAM cold working set and evictCold retains digests', () async {
      final String dir = p.join(tmp.path, 'disk-hot-cold');
      final cache = AnalysisByteCache(
        maxBytes: 256 << 20,
        disk: DiskTier(dir, maxBytes: 64 << 20),
        hotRamBytes: 1024,
        coldRamBytes: 100,
      );
      addTearDown(cache.disk!.flush);
      cache.put('salt/lib.digest', Uint8List(32));
      cache.put('salt/a.unlinked2', Uint8List(60));
      cache.put('salt/b.linked', Uint8List(60));
      await cache.disk!.flush();

      // Cold working set caps at 100 B (so a.unlinked2 evicted from RAM),
      // while b.linked and .digest stay hot in RAM and a.unlinked2 still reads from disk.
      expect(cache.coldBytes, 60);
      expect(cache.getKept('salt/lib.digest'), isNotNull);
      expect(cache.getKept('salt/a.unlinked2'), isNull);
      expect(cache.get('salt/a.unlinked2'), hasLength(60));

      final int dropped = cache.evictCold();
      expect(dropped, 60);
      expect(cache.coldBytes, 0);
      expect(cache.getKept('salt/lib.digest'), isNotNull);
      expect(cache.get('salt/b.linked'), hasLength(60));
    });

    test('SaltedByteStore retains only 1 replaced version when DiskTier is attached', () async {
      final String dir = p.join(tmp.path, 'disk-replaced');
      final diskByteCache = AnalysisByteCache(
        maxBytes: 1 << 20,
        disk: DiskTier(dir, maxBytes: 1 << 20),
      );
      addTearDown(diskByteCache.disk!.flush);
      final diskStore = SaltedByteStore(diskByteCache, 's')
        ..takesReplaced = (_, {required was, required now}) => false;

      diskStore.putGet('a.linked', Uint8List.fromList([1]));
      diskStore.putGet('a.linked.digest', Uint8List.fromList([1]));
      diskStore.putGet('a.linked', Uint8List.fromList([2]));
      diskStore.putGet('a.linked.digest', Uint8List.fromList([2]));
      diskStore.putGet('a.linked', Uint8List.fromList([3]));
      diskStore.putGet('a.linked.digest', Uint8List.fromList([3]));

      expect(diskByteCache.getKept('s/a.linked~1'), [2]);
      expect(diskByteCache.getKept('s/a.linked~2'), isNull);

      final memByteCache = AnalysisByteCache(maxBytes: 1 << 20);
      final memStore = SaltedByteStore(memByteCache, 's')
        ..takesReplaced = (_, {required was, required now}) => false;
      memStore.putGet('a.linked', Uint8List.fromList([1]));
      memStore.putGet('a.linked.digest', Uint8List.fromList([1]));
      memStore.putGet('a.linked', Uint8List.fromList([2]));
      memStore.putGet('a.linked.digest', Uint8List.fromList([2]));
      memStore.putGet('a.linked', Uint8List.fromList([3]));
      memStore.putGet('a.linked.digest', Uint8List.fromList([3]));

      expect(memByteCache.getKept('s/a.linked~1'), [2]);
      expect(memByteCache.getKept('s/a.linked~2'), [1]);
      await diskByteCache.disk!.flush();
    });
  });

  group('requestSalt', () {
    String referenceInputDigest(
      String path,
      Map<String, Uint8List> inputDigests,
    ) {
      final String norm = p.normalize(p.absolute(path));
      final Uint8List? given = inputDigests[norm];
      if (given != null && given.isNotEmpty) return 'bazel:${_testHex(given)}';
      final file = File(norm);
      if (!file.existsSync()) return 'missing';
      return 'sha256:${sha256.convert(file.readAsBytesSync())}';
    }

    String referenceSaltPath(String rawPath) {
      final String norm = p.normalize(p.absolute(rawPath));
      final List<String> parts = p.split(norm);
      for (int i = parts.length - 1; i >= 0; i--) {
        if (parts[i] == 'bazel-workers' &&
            i + 2 < parts.length &&
            parts[i + 1].startsWith('worker-')) {
          return p.posix.joinAll(parts.sublist(i + 2));
        }
        if (parts[i] == 'execroot' && i + 1 < parts.length) {
          return p.posix.joinAll(parts.sublist(i + 1));
        }
      }
      return norm;
    }

    String referenceSalt({
      required String sdkPath,
      required String sdkSummaryPath,
      required List<String> summaryPaths,
      required String packageConfigPath,
      required Map<String, Uint8List> inputDigests,
      bool summaryDigests = true,
    }) {
      final summaries = <({String key, String abs})>[
        for (final String raw in summaryPaths)
          (key: referenceSaltPath(raw), abs: p.normalize(p.absolute(raw))),
      ]..sort((a, b) => a.key.compareTo(b.key));
      final lines = <String>[
        'rules_dart-analysis-cache-5',
        'sdk\t${referenceSaltPath(sdkPath)}',
        'sdk-summary\t${referenceInputDigest(sdkSummaryPath, inputDigests)}',
        for (final s in summaries)
          if (summaryDigests)
            'summary\t${s.key}\t${referenceInputDigest(s.abs, inputDigests)}'
          else
            'summary\t${s.key}',
      ];
      final config = File(packageConfigPath);
      lines.add(
        'packages\t${config.existsSync() ? sha256.convert(config.readAsBytesSync()) : 'missing'}',
      );
      return sha256.convert(utf8.encode(lines.join('\n'))).toString();
    }

    test('matches from-scratch salt across request sequences', () {
      final packageConfig = File(p.join(tmp.path, 'salt_seq_pkg_config.json'))
        ..writeAsStringSync('{"configVersion":2,"packages":[]}');
      final String sdkPath = p.join(tmp.path, 'dart-sdk');
      final String sdkSummaryPath = p.join(tmp.path, 'sdk.sum');
      final String a = p.join(tmp.path, 'bazel-out', 'a.sum');
      final String b = p.join(tmp.path, 'bazel-out', 'b.sum');
      final String c = p.join(tmp.path, 'bazel-out', 'c.sum');
      final String d = p.join(tmp.path, 'bazel-out', 'd.sum');
      final String e = p.join(tmp.path, 'bazel-out', 'e.sum');
      final dFile = File(d);
      dFile.parent.createSync(recursive: true);
      dFile.writeAsStringSync('d summary');
      final String keyA = p.normalize(p.absolute(a));
      final String keyB = p.normalize(p.absolute(b));
      final String keyC = p.normalize(p.absolute(c));
      final String keyD = p.normalize(p.absolute(d));
      final String keySdk = p.normalize(p.absolute(sdkSummaryPath));
      final baseDigests = <String, Uint8List>{
        keySdk: Uint8List.fromList([1, 2]),
        keyA: Uint8List.fromList([3, 4]),
        keyB: Uint8List.fromList([5, 6]),
        keyC: Uint8List.fromList([7, 8]),
      };
      final changedBDigests = <String, Uint8List>{
        ...baseDigests,
        keyB: Uint8List.fromList([9, 9]),
      };
      final addedDigests = <String, Uint8List>{
        ...changedBDigests,
        keyD: Uint8List.fromList([10, 11]),
      };
      final requests =
          <
            ({
              List<String> paths,
              Map<String, Uint8List> digests,
              bool summaryDigests,
            })
          >[
            (paths: [a, b, c], digests: baseDigests, summaryDigests: true),
            (paths: [a, b, c], digests: baseDigests, summaryDigests: true),
            (paths: [c, a, b], digests: baseDigests, summaryDigests: true),
            (paths: [c, a, b], digests: changedBDigests, summaryDigests: true),
            (paths: [c, a], digests: changedBDigests, summaryDigests: true),
            (paths: [a, c, d], digests: addedDigests, summaryDigests: true),
            (paths: [a, c, d], digests: addedDigests, summaryDigests: false),
            (paths: [a, c, d], digests: changedBDigests, summaryDigests: true),
            (paths: [a, c, e], digests: changedBDigests, summaryDigests: true),
            (paths: [a, c, e], digests: changedBDigests, summaryDigests: true),
          ];
      for (final request in requests) {
        final String actual = requestSalt(
          sdkPath: sdkPath,
          sdkSummaryPath: sdkSummaryPath,
          summaryPaths: request.paths,
          packageConfigPath: packageConfig.path,
          inputDigests: request.digests,
          summaryDigests: request.summaryDigests,
        );
        final String expected = referenceSalt(
          sdkPath: sdkPath,
          sdkSummaryPath: sdkSummaryPath,
          summaryPaths: request.paths,
          packageConfigPath: packageConfig.path,
          inputDigests: request.digests,
          summaryDigests: request.summaryDigests,
        );
        expect(actual, expected);
      }
    });
  });

  group('AnalyzeShortDir slots', () {
    test('recreates a slot deleted before its lock is opened', () {
      final Directory shared = tmp.createTempSync('slot_deleted_before_open');
      addTearDown(() => shared.deleteSync(recursive: true));
      String? firstSlot;
      afterSlotCreateForTesting = (String slot) {
        if (firstSlot != null) return;
        firstSlot = slot;
        Directory(slot).deleteSync(recursive: true);
      };
      addTearDown(() => afterSlotCreateForTesting = null);
      final shortDir = AnalyzeShortDir(
        tempDir: shared.path,
        staleAge: Duration.zero,
      );
      addTearDown(shortDir.close);
      final String acquired = shortDir.dir();
      expect(firstSlot, isNotNull);
      expect(p.basename(acquired), p.basename(firstSlot!));
      expect(Directory(acquired).existsSync(), isTrue);
    });

    test('fails after bounded retries when a slot keeps disappearing', () {
      final Directory shared = tmp.createTempSync('slot_keeps_disappearing');
      addTearDown(() => shared.deleteSync(recursive: true));
      var attempts = 0;
      afterSlotCreateForTesting = (String slot) {
        attempts++;
        Directory(slot).deleteSync(recursive: true);
      };
      addTearDown(() => afterSlotCreateForTesting = null);
      final shortDir = AnalyzeShortDir(
        tempDir: shared.path,
        staleAge: Duration.zero,
      );
      expect(shortDir.dir, throwsA(isA<PathNotFoundException>()));
      expect(attempts, greaterThan(1));
      expect(attempts, lessThanOrEqualTo(10));
    });

    test('relocks a slot whose lock was replaced after lockSync', () async {
      if (Platform.isWindows) return;
      final Directory shared = tmp.createTempSync('slot_replaced_after_lock');
      addTearDown(() => shared.deleteSync(recursive: true));
      String? firstSlot;
      afterSlotLockForTesting = (String slot) {
        if (firstSlot != null) return;
        firstSlot = slot;
        Directory(slot).deleteSync(recursive: true);
        Directory(slot).createSync(recursive: true);
        File(p.join(slot, '.lock')).createSync();
      };
      addTearDown(() => afterSlotLockForTesting = null);
      final String holder = _writeLockHolder(tmp);
      final shortDir = AnalyzeShortDir(
        tempDir: shared.path,
        staleAge: Duration.zero,
      );
      addTearDown(shortDir.close);
      final String acquired = shortDir.dir();
      expect(firstSlot, isNotNull);
      expect(p.basename(acquired), p.basename(firstSlot!));
      expect(Directory(acquired).existsSync(), isTrue);
      expect(await _tryLockInChild(holder, p.join(acquired, '.lock')), isFalse);
    });

    test('recreates a slot whose marker is deleted after locking', () {
      final Directory shared = tmp.createTempSync('slot_marker_deleted');
      addTearDown(() => shared.deleteSync(recursive: true));
      String? firstSlot;
      afterSlotLockForTesting = (String slot) {
        if (firstSlot != null) return;
        firstSlot = slot;
        File(p.join(slot, '.guard')).deleteSync();
      };
      addTearDown(() => afterSlotLockForTesting = null);
      final shortDir = AnalyzeShortDir(
        tempDir: shared.path,
        staleAge: Duration.zero,
      );
      addTearDown(shortDir.close);
      final String acquired = shortDir.dir();
      expect(firstSlot, isNotNull);
      expect(p.basename(acquired), p.basename(firstSlot!));
      expect(Directory(acquired).existsSync(), isTrue);
      expect(File(p.join(acquired, '.lock')).existsSync(), isTrue);
    });

    test('recreates a slot whose marker is deleted after listing it', () {
      final Directory shared = tmp.createTempSync('slot_marker_listed');
      addTearDown(() => shared.deleteSync(recursive: true));
      String? firstSlot;
      afterSlotListForTesting = (String slot) {
        if (firstSlot != null) return;
        firstSlot = slot;
        File(p.join(slot, '.guard')).deleteSync();
      };
      addTearDown(() => afterSlotListForTesting = null);
      final shortDir = AnalyzeShortDir(
        tempDir: shared.path,
        staleAge: Duration.zero,
      );
      addTearDown(shortDir.close);
      final String acquired = shortDir.dir();
      expect(firstSlot, isNotNull);
      expect(p.basename(acquired), p.basename(firstSlot!));
      expect(Directory(acquired).existsSync(), isTrue);
    });

    test('recreates a slot whose directory is deleted after listing it', () {
      final Directory shared = tmp.createTempSync('slot_listed_deleted');
      addTearDown(() => shared.deleteSync(recursive: true));
      String? firstSlot;
      afterSlotListForTesting = (String slot) {
        if (firstSlot != null) return;
        firstSlot = slot;
        Directory(slot).deleteSync(recursive: true);
      };
      addTearDown(() => afterSlotListForTesting = null);
      final shortDir = AnalyzeShortDir(
        tempDir: shared.path,
        staleAge: Duration.zero,
      );
      addTearDown(shortDir.close);
      final String acquired = shortDir.dir();
      expect(firstSlot, isNotNull);
      expect(p.basename(acquired), p.basename(firstSlot!));
      expect(Directory(acquired).existsSync(), isTrue);
    }, skip: Platform.isWindows ? 'Windows cannot delete an open file' : false);

    test('cleanup skips a slot whose lock is held', () async {
      final Directory shared = tmp.createTempSync('slot_cleanup_locked');
      addTearDown(() => shared.deleteSync(recursive: true));
      final String analyzeRoot = p.join(shared.path, 'rules_dart_analyze');
      final String lockedSlot = p.join(analyzeRoot, 's.0');
      Directory(lockedSlot).createSync(recursive: true);
      final String lockPath = p.join(lockedSlot, '.lock');
      File(lockPath)
        ..createSync()
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 1)),
        );
      final String holder = _writeLockHolder(tmp);
      final Process proc = await _startLockHolder(holder, lockPath);
      addTearDown(() => _stopLockHolder(proc));
      final shortDir = AnalyzeShortDir(
        tempDir: shared.path,
        staleAge: Duration.zero,
      );
      addTearDown(shortDir.close);
      final String acquired = shortDir.dir();
      expect(p.basename(acquired), isNot('s.0'));
      expect(Directory(lockedSlot).existsSync(), isTrue);
      expect(await _tryLockInChild(holder, lockPath), isFalse);
    });

    test(
      'isolates racing acquisitions and cleanups keep slots intact',
      () async {
        final Directory shared = tmp.createTempSync('slot_stress');
        addTearDown(() => shared.deleteSync(recursive: true));
        final String rootDir = shared.path;
        const rounds = 40;
        final futures = <Future<void>>[];
        for (final project in ['alpha', 'beta', 'gamma', 'delta']) {
          final String projectPath = p.join(rootDir, 'project_$project');
          futures.add(
            Isolate.run(() => _runSlotStress(rootDir, projectPath, rounds)),
          );
        }
        futures.add(Isolate.run(() => _runShortSlotStress(rootDir, rounds)));
        await Future.wait(futures).timeout(const Duration(seconds: 30));
      },
    );
  });
}

String _testHex(Uint8List bytes) {
  final buffer = StringBuffer();
  for (final b in bytes) {
    buffer.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// On Linux, returns open `/proc/self/fd` targets under [baseDir] ending with `.lock`.
Set<String> _openLockFds(String baseDir) {
  if (!Platform.isLinux) return const {};
  final fdDir = Directory('/proc/self/fd');
  if (!fdDir.existsSync()) return const {};
  final String prefix = p.normalize(p.absolute(baseDir));
  final found = <String>{};
  for (final FileSystemEntity e in fdDir.listSync(followLinks: false)) {
    if (e is! Link) continue;
    try {
      final String target = e.targetSync();
      if (target.startsWith(prefix) && target.endsWith('.lock')) {
        found.add(target);
      }
    } on FileSystemException {
      // Closed concurrently.
    }
  }
  return found;
}

/// Windows does not delete a file that is open, and a racing clean-up opens the
/// lock of each slot it looks at. `close` tries for some milliseconds there and
/// leaves the slot to the clean-up of a later process.
final bool _leavesNoSlotBehind = !Platform.isWindows;

Future<void> _runSlotStress(String tempDir, String project, int rounds) async {
  for (var i = 0; i < rounds; i++) {
    final sessions = AnalysisSessions(
      maxFiles: 100,
      tempDir: tempDir,
      staleAge: Duration.zero,
    );
    final String dir = sessions.projectDir(project);
    final String slot = p.dirname(dir);
    if (!Directory(slot).existsSync()) {
      throw StateError('slot disappeared after acquire: $slot');
    }
    Directory(dir).createSync(recursive: true);
    final marker = File(p.join(dir, 'marker'))..writeAsStringSync('$i');
    await Future<void>.delayed(Duration.zero);
    if (!marker.existsSync()) {
      throw StateError('slot contents deleted while held: $slot');
    }
    await sessions.close();
    if (_leavesNoSlotBehind && Directory(slot).existsSync()) {
      throw StateError('slot left behind after close: $slot');
    }
  }
}

Future<void> _runShortSlotStress(String tempDir, int rounds) async {
  for (var i = 0; i < rounds; i++) {
    final shortDir = AnalyzeShortDir(tempDir: tempDir, staleAge: Duration.zero);
    final String dir = shortDir.dir();
    if (!Directory(dir).existsSync()) {
      throw StateError('short slot disappeared after acquire: $dir');
    }
    final marker = File(p.join(dir, 'marker'))..writeAsStringSync('$i');
    await Future<void>.delayed(Duration.zero);
    if (!marker.existsSync()) {
      throw StateError('short slot contents deleted while held: $dir');
    }
    await shortDir.close();
    if (_leavesNoSlotBehind && Directory(dir).existsSync()) {
      throw StateError('short slot left behind after close: $dir');
    }
  }
}

String _writeLockHolder(Directory dir) {
  final script = File(p.join(dir.path, 'lock_holder.dart'));
  if (script.existsSync()) return script.path;
  script.writeAsStringSync(
    "import 'dart:io';\n"
    'Future<void> main(List<String> args) async {\n'
    '  final mode = args[0];\n'
    '  final lock = File(args[1]).openSync(mode: FileMode.append);\n'
    '  try {\n'
    '    lock.lockSync(FileLock.exclusive);\n'
    '  } on FileSystemException {\n'
    "    if (mode == 'try') exit(2);\n"
    '    rethrow;\n'
    '  }\n'
    "  if (mode == 'try') {\n"
    '    lock.unlockSync();\n'
    '    lock.closeSync();\n'
    '    exit(0);\n'
    '  }\n'
    "  stdout.writeln('held');\n"
    '  await stdout.flush();\n'
    '  await stdin.drain<void>();\n'
    '}\n',
  );
  return script.path;
}

Future<bool> _tryLockInChild(String holderScript, String lockPath) async {
  final file = File(lockPath);
  if (!file.existsSync()) return true;
  final ProcessResult res = await Process.run(Platform.resolvedExecutable, [
    holderScript,
    'try',
    lockPath,
  ]);
  return res.exitCode == 0;
}

Future<Process> _startLockHolder(String holderScript, String lockPath) async {
  final Process proc = await Process.start(Platform.resolvedExecutable, [
    holderScript,
    'hold',
    lockPath,
  ]);
  final String line = await proc.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first
      .timeout(const Duration(seconds: 60));
  expect(line, 'held');
  return proc;
}

Future<void> _stopLockHolder(Process proc) async {
  try {
    await proc.stdin.close();
  } on IOException {
    // Already exited: its pipe is gone and so is its lock.
  }
  await proc.exitCode.timeout(
    const Duration(seconds: 60),
    onTimeout: () {
      proc.kill();
      return proc.exitCode;
    },
  );
}

final class _Loading implements CycleLoading {
  const _Loading({this.loses = false, this.loaded = false});

  final bool loses;
  final bool loaded;

  @override
  bool losesWhenStored() => loses;

  @override
  bool hasElements() => loaded;
}
