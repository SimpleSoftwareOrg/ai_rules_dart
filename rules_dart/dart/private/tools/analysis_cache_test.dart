// The `analyzer_summary` worker's cache between requests (`analysis_cache.dart`):
// a request served from it prints, exits and writes exactly what one without
// it does, and reads from the store what it did not change.
import 'dart:convert';
import 'dart:io';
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

/// One request's result.
typedef _Run = ({int code, String printed, Map<String, Uint8List?> files});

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

    test('is empty when fineDependencies is enabled', () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        storeMinInputs: 0,
        fineDependencies: true,
      );
      final List<String> sums = await summaries(base);
      final _Run r = await run(args('fine', user, sums), cache: cache);
      expect(r.code, 0, reason: r.printed);
      expect(unused(r), isEmpty);
    });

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
        '--x',
      ];
      final AnalysisCache? cache = takeAnalysisCacheFlags(args);
      expect(args, ['--x']);
      expect(cache!.store.maxBytes, 12 << 20);
      expect(cache.verify, isTrue);
      expect(cache.storeMinInputs, 7);
      expect(takeAnalysisCacheFlags(['--analysis-cache-mb=0']), isNull);
      final AnalysisCache defaults = takeAnalysisCacheFlags([])!;
      expect(defaults.store.maxBytes, defaultAnalysisCacheMb << 20);
      expect(defaults.storeMinInputs, defaultAnalysisStoreMinInputs);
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

    test('a language version comment summarizes again', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      final Map<String, String> files = chain('v', 3);
      await both('version', files, cache);
      files['f1.dart'] = '// @dart=2.19\n${files['f1.dart']!}';
      expect(await both('version', files, cache), contains('replay=miss'));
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
        files.single.writeAsBytesSync([...bytes.sublist(0, 32), 9, 9, 9]);
        final third = AnalysisByteCache(
          maxBytes: 1 << 20,
          disk: DiskTier(dir, maxBytes: 1 << 20),
        );
        expect(third.get('a/key'), isNull);
        expect(files.single.existsSync(), isFalse);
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

      test('requestSalt line cache matches naive salt across digests, uncached paths, special chars, and cap rollover', () {
        clearSummaryLineCacheForTesting();
        addTearDown(clearSummaryLineCacheForTesting);

        String hexOf(Uint8List bytes) =>
            [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();

        String naiveSalt({
          required String sdkPath,
          required String sdkSummaryPath,
          required List<String> summaryPaths,
          required String packageConfigPath,
          required Map<String, Uint8List> inputDigests,
          bool summaryDigests = true,
        }) {
          String saltPath(String rawPath) {
            final String norm = p.normalize(p.absolute(rawPath));
            final List<String> parts = p.split(norm);
            for (var i = 0; i < parts.length; i++) {
              if (parts[i] == 'execroot' && i + 1 < parts.length) {
                return p.posix.joinAll(parts.sublist(i + 1));
              }
            }
            return norm;
          }

          final sorted = <({String key, String abs})>[
            for (final String raw in summaryPaths)
              (key: saltPath(raw), abs: p.normalize(p.absolute(raw))),
          ]..sort((a, b) => a.key.compareTo(b.key));
          final lines = <String>[
            'rules_dart-analysis-cache-3',
            'sdk\t${saltPath(sdkPath)}',
            'sdk-summary\t${inputDigest(sdkSummaryPath, inputDigests)}',
            for (final s in sorted)
              if (summaryDigests)
                'summary\t${s.key}\t${inputDigest(s.abs, inputDigests)}'
              else
                'summary\t${s.key}',
          ];
          final config = File(packageConfigPath);
          lines.add(
            'packages\t${config.existsSync() ? sha256.convert(config.readAsBytesSync()) : 'missing'}',
          );
          return sha256.convert(utf8.encode(lines.join('\n'))).toString();
        }

        final saltDir = Directory(p.join(tmp.path, 'salt_line_cache'))
          ..createSync(recursive: true);
        final String sdkPath = p.join(saltDir.path, 'dart-sdk');
        final String sdkSumPath = p.join(saltDir.path, 'sdk.sum');
        final pkgConfig = File(p.join(saltDir.path, 'pkg_config.json'))
          ..writeAsStringSync('{"configVersion":2,"packages":[]}');
        final uncachedFile = File(p.join(saltDir.path, 'uncached.sum'))
          ..writeAsStringSync('v1');
        final specialFile = File(p.join(saltDir.path, 'sp ace_ümlaut_日本語.sum'))
          ..writeAsStringSync('special');
        final String workerRelSummary = p.join(
          saltDir.path,
          'execroot',
          '_main',
          'bazel-out',
          'k8-fastbuild',
          'bin',
          'dep.sum',
        );

        final sdkSumDigest = Uint8List.fromList([1, 2, 3, 4]);
        final d1 = Uint8List.fromList([10, 11, 12, 13]);
        final d2 = Uint8List.fromList([20, 21, 22, 23]);
        final summaries = <String>[
          specialFile.path,
          uncachedFile.path,
          workerRelSummary,
          specialFile.path, // duplicate argument preserves multiset count
        ];
        final digests = <String, Uint8List>{
          p.normalize(p.absolute(sdkSumPath)): sdkSumDigest,
          p.normalize(p.absolute(specialFile.path)): d1,
          p.normalize(p.absolute(workerRelSummary)): d2,
        };

        // Cold fill + warm repeat. Only the 2 paths with non-empty digests cache.
        final String expected1 = naiveSalt(
          sdkPath: sdkPath,
          sdkSummaryPath: sdkSumPath,
          summaryPaths: summaries,
          packageConfigPath: pkgConfig.path,
          inputDigests: digests,
        );
        expect(
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
          expected1,
        );
        expect(summaryLineCacheLengthForTesting, 2);
        expect(
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
          expected1,
        );
        expect(summaryLineCacheLengthForTesting, 2);

        // Uncached path changes on disk without an inputDigest -> salt changes.
        uncachedFile.writeAsStringSync('v2');
        expect(
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
          naiveSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
        );

        // Digest change invalidates only that path's cached line.
        digests[p.normalize(p.absolute(specialFile.path))] = Uint8List.fromList(
          [99, 98, 97, 96],
        );
        expect(
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
          naiveSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
        );
        expect(summaryLineCacheLengthForTesting, 2);

        // Removing a Bazel digest drops the stale cache entry instead of reusing it.
        digests.remove(p.normalize(p.absolute(workerRelSummary)));
        expect(
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
          naiveSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
          ),
        );
        expect(summaryLineCacheLengthForTesting, 1);

        // summaryDigests: false matches naive output as well.
        expect(
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
            summaryDigests: false,
          ),
          naiveSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: summaries,
            packageConfigPath: pkgConfig.path,
            inputDigests: digests,
            summaryDigests: false,
          ),
        );

        // Rollover past 200,000 cached lines clears cleanly and preserves hash.
        clearSummaryLineCacheForTesting();
        final fixedDigest = Uint8List.fromList([7, 7, 7, 7]);
        for (var batch = 0; batch < 100; batch++) {
          final batchPaths = <String>[];
          final batchDigests = <String, Uint8List>{
            p.normalize(p.absolute(sdkSumPath)): sdkSumDigest,
          };
          for (var i = 0; i < 2000; i++) {
            final String path = p.join(saltDir.path, 'cap_${batch}_$i.sum');
            batchPaths.add(path);
            batchDigests[p.normalize(path)] = fixedDigest;
          }
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: batchPaths,
            packageConfigPath: pkgConfig.path,
            inputDigests: batchDigests,
          );
        }
        expect(summaryLineCacheLengthForTesting, 200000);
        final String overflowPath = p.join(saltDir.path, 'overflow.sum');
        final overflowDigests = <String, Uint8List>{
          p.normalize(p.absolute(sdkSumPath)): sdkSumDigest,
          p.normalize(overflowPath): fixedDigest,
        };
        expect(
          requestSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: [overflowPath],
            packageConfigPath: pkgConfig.path,
            inputDigests: overflowDigests,
          ),
          naiveSalt(
            sdkPath: sdkPath,
            sdkSummaryPath: sdkSumPath,
            summaryPaths: [overflowPath],
            packageConfigPath: pkgConfig.path,
            inputDigests: overflowDigests,
          ),
        );
        expect(summaryLineCacheLengthForTesting, 1);
        expect(hexOf(fixedDigest), '07070707');
      });

      test('summaryIdentityKey line cache matches naive identity across digests, special chars, and cap rollover', () {
        clearIdentityLineCacheForTesting();
        addTearDown(clearIdentityLineCacheForTesting);

        String hexOf(Uint8List bytes) =>
            [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();

        String naiveIdentity(
          String cwd,
          List<String> rawArgs,
          Set<String> sources,
          Map<String, Uint8List> digests,
        ) {
          final List<String> others = [
            for (final MapEntry<String, Uint8List> e in digests.entries)
              if (!sources.contains(e.key)) '${e.key}\t${hexOf(e.value)}',
          ]..sort();
          return sha256
              .convert(
                utf8.encode([cwd, ...rawArgs, '', ...others].join('\u0000')),
              )
              .toString();
        }

        final idDir = Directory(p.join(tmp.path, 'identity_line_cache'))
          ..createSync(recursive: true);
        final String cwd = Directory.current.path;
        final String ownSrc = p.join(idDir.path, 'own.dart');
        final String depSrc = p.join(idDir.path, 'dep.dart');
        final String prefixPath = p.join(idDir.path, 'lib_ümlaut');
        final String deeperPath = p.join(
          idDir.path,
          'lib_ümlaut',
          'nested 日本語.sum',
        );
        final String spacePath = p.join(idDir.path, 'with space.sum');
        final rawArgs = <String>[
          'summarize',
          '--stage-from',
          ownSrc,
          '--dep-from',
          depSrc,
          '--summary',
          deeperPath,
          '--summary',
          spacePath,
        ];
        final sources = <String>{
          p.normalize(p.absolute(ownSrc)),
          p.normalize(p.absolute(depSrc)),
        };
        final digests = <String, Uint8List>{
          p.normalize(p.absolute(ownSrc)): Uint8List.fromList([1, 2, 3]),
          p.normalize(p.absolute(depSrc)): Uint8List.fromList([4, 5, 6]),
          p.normalize(p.absolute(prefixPath)): Uint8List.fromList([7, 8, 9]),
          p.normalize(p.absolute(deeperPath)): Uint8List.fromList([10, 11, 12]),
          p.normalize(p.absolute(spacePath)): Uint8List.fromList([13, 14, 15]),
        };

        final String first = summaryIdentityKey(
          cwd: cwd,
          rawArgs: rawArgs,
          sources: sources,
          inputDigests: digests,
        );
        expect(first, naiveIdentity(cwd, rawArgs, sources, digests));
        expect(identityLineCacheLengthForTesting, 3);

        // Warm cache hit produces identical key.
        expect(
          summaryIdentityKey(
            cwd: cwd,
            rawArgs: rawArgs,
            sources: sources,
            inputDigests: digests,
          ),
          first,
        );
        expect(identityLineCacheLengthForTesting, 3);

        // Changed non-source digest updates cached line and matches naive key.
        digests[p.normalize(p.absolute(deeperPath))] = Uint8List.fromList([
          99,
          100,
          101,
        ]);
        expect(
          summaryIdentityKey(
            cwd: cwd,
            rawArgs: rawArgs,
            sources: sources,
            inputDigests: digests,
          ),
          naiveIdentity(cwd, rawArgs, sources, digests),
        );

        // Empty rawArgs boundary matches naive join as well.
        expect(
          summaryIdentityKey(
            cwd: cwd,
            rawArgs: const [],
            sources: sources,
            inputDigests: digests,
          ),
          naiveIdentity(cwd, const [], sources, digests),
        );

        // Rollover past 200,000 entries clears cleanly and preserves key.
        clearIdentityLineCacheForTesting();
        final fixedDigest = Uint8List.fromList([1, 3, 5, 7]);
        final capDigests = <String, Uint8List>{
          p.normalize(p.absolute(ownSrc)): Uint8List.fromList([1]),
          p.normalize(p.absolute(depSrc)): Uint8List.fromList([2]),
        };
        for (var i = 0; i < 200000; i++) {
          capDigests[p.join(idDir.path, 'cap_$i.sum')] = fixedDigest;
        }
        expect(
          summaryIdentityKey(
            cwd: cwd,
            rawArgs: rawArgs,
            sources: sources,
            inputDigests: capDigests,
          ),
          naiveIdentity(cwd, rawArgs, sources, capDigests),
        );
        expect(identityLineCacheLengthForTesting, 200000);

        final String overflowKey = p.join(idDir.path, 'overflow.sum');
        final nextDigests = <String, Uint8List>{
          p.normalize(p.absolute(ownSrc)): Uint8List.fromList([1]),
          p.normalize(p.absolute(depSrc)): Uint8List.fromList([2]),
          overflowKey: fixedDigest,
        };
        expect(
          summaryIdentityKey(
            cwd: cwd,
            rawArgs: rawArgs,
            sources: sources,
            inputDigests: nextDigests,
          ),
          naiveIdentity(cwd, rawArgs, sources, nextDigests),
        );
        expect(identityLineCacheLengthForTesting, 1);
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
