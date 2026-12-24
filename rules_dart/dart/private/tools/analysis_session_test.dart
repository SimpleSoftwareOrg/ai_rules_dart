// The `analyzer_summary` worker's analyze sessions (`analysis_cache.dart`): a
// request a session answers prints, exits and writes exactly what one without
// it does, and a change the session cannot follow opens a new one.
//
// It sets a hook of the analyzer meant for tests, which the analyzer knows by
// their directory.
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:analyzer/file_system/file_system.dart' as fs;
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/src/binary/binary_reader.dart' show BinaryReader;
import 'package:analyzer/src/binary/binary_writer.dart' show BinaryWriter;
import 'package:analyzer/src/dart/analysis/driver.dart'
    show AnalysisDriver, testFineAfterLibraryAnalyzerHook;
import 'package:analyzer/src/dart/element/element.dart' show LibraryImportImpl;
import 'package:analyzer/src/fine/library_manifest.dart' show LibraryManifest;
import 'package:analyzer/src/fine/manifest_id.dart'
    show ManifestIdTableBuilder, ManifestItemId;
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:rules_dart_worker/worker_tool_fs.dart';
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analyzer_summary.dart';
import 'api_edit_variants.dart';
import 'bundle_manifests.dart';
import 'lib/worker_timing.dart';
import 'library_loading.dart' show LettingGo, letGoForTesting;
import 'summary_offsets.dart';

final Directory _sdkDir = File(Platform.resolvedExecutable).parent.parent;

/// One request's result.
typedef _Run = ({int code, String printed, Uint8List? stamp, String timing});

/// The texts of a dependency's libraries and of a target's files.
typedef _Sources = ({Map<String, String> libraries, Map<String, String> files});

/// A request after edits of some libraries of its dependency and [files].
typedef _Ask = Future<_Run> Function({
  String? libP,
  String? libQ,
  String? libX,
  Map<String, String> files,
});

void main() {
  late Directory tmp;
  late File sdkSummary;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('analysis_session_test').absolute;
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

  _Target target(String name) =>
      _Target(name, p.join(tmp.path, name), sdkSummary.path);

  /// Runs [t]'s request, with [cache] when given.
  Future<_Run> run(
    _Target t, {
    AnalysisCache? cache,
    fs.ResourceProvider? resourceProvider,
  }) async {
    final ({List<String> args, Map<String, Uint8List> digests}) r = t.write();
    if (File(t.stamp).existsSync()) File(t.stamp).deleteSync();
    final printed = StringBuffer();
    final timing = WorkerTiming('t');
    final int code = await runCachedRequest(
      r.args,
      outSink: printed,
      errSink: printed,
      resourceProvider: resourceProvider ?? PhysicalResourceProvider.INSTANCE,
      analysisCache: cache,
      inputDigests: r.digests,
      timing: timing,
    );
    return (
      code: code,
      printed: printed.toString(),
      stamp: File(t.stamp).existsSync()
          ? File(t.stamp).readAsBytesSync()
          : null,
      timing: timing.line(),
    );
  }

  /// Runs [t] with [cache] and without, and expects the two to agree.
  Future<_Run> runBoth(_Target t, AnalysisCache cache) async {
    final _Run cached = await run(t, cache: cache);
    // Nothing is left in the action's output directory.
    expect(Directory(t.project).existsSync(), isFalse);
    final _Run fresh = await run(t);
    expect(cached.code, fresh.code, reason: cached.printed);
    expect(cached.printed, fresh.printed);
    expect(cached.stamp, fresh.stamp);
    return cached;
  }

  /// A package of [n] libraries in a chain, each calling the one before.
  Map<String, String> chain(String prefix, int n, {String body = '1'}) => {
    for (var i = 0; i < n; i++)
      'f$i.dart': [
        if (i > 0) "import 'f${i - 1}.dart';",
        'int ${prefix}F$i() => ${i > 0 ? '${prefix}F${i - 1}() + ' : ''}$body;',
      ].join('\n'),
  };

  /// Writes [libraries], by file name, as package `dep`'s in [dep], and
  /// summarizes them to `dep.sum` and `dep.digest` there.
  Future<void> summarizeLibraries(
    Directory dep,
    Map<String, String> libraries,
  ) async {
    for (final MapEntry(:key, :value) in libraries.entries) {
      File(p.join(dep.path, 'lib', key))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(value);
    }
    File(p.join(dep.path, 'package_config.json')).writeAsStringSync(
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {
            'name': 'dep',
            'rootUri': p.toUri(dep.path).toString(),
            'packageUri': 'lib/',
            'languageVersion': '3.3',
          },
        ],
      }),
    );
    final out = StringBuffer();
    final int code = await runSingleRequest(
      [
        'summarize',
        '--sdk',
        _sdkDir.path,
        '--sdk-summary',
        sdkSummary.path,
        '--packages',
        p.join(dep.path, 'package_config.json'),
        for (final String name in libraries.keys) ...[
          '--source',
          p.join(dep.path, 'lib', name),
          '--uri',
          'package:dep/$name',
        ],
        '--out',
        p.join(dep.path, 'dep.sum'),
        '--digest-out',
        p.join(dep.path, 'dep.digest'),
      ],
      outSink: out,
      errSink: out,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );
    expect(code, 0, reason: '$out');
  }

  /// Writes [text] as package `dep`'s library in [dep], and [extra], if
  /// any, as a second, and summarizes them to `dep.sum` there.
  Future<void> summarizeDep(
    Directory dep,
    String text, {
    String? extra,
    String packageName = 'dep',
    ({String name, Directory dir})? uses,
  }) async {
    File(p.join(dep.path, 'lib', 'd.dart'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
    if (extra != null) {
      File(p.join(dep.path, 'lib', 'e.dart')).writeAsStringSync(extra);
    }
    File(p.join(dep.path, 'package_config.json')).writeAsStringSync(
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {
            'name': packageName,
            'rootUri': p.toUri(dep.path).toString(),
            'packageUri': 'lib/',
            'languageVersion': '3.0',
          },
          if (uses != null)
            {
              'name': uses.name,
              'rootUri': p.toUri(uses.dir.path).toString(),
              'packageUri': 'lib/',
              'languageVersion': '3.0',
            },
        ],
      }),
    );
    final out = StringBuffer();
    final int code = await runSingleRequest(
      [
        'summarize',
        '--sdk',
        _sdkDir.path,
        '--sdk-summary',
        sdkSummary.path,
        '--packages',
        p.join(dep.path, 'package_config.json'),
        '--source',
        p.join(dep.path, 'lib', 'd.dart'),
        '--uri',
        'package:$packageName/d.dart',
        if (uses != null) ...['--summary', p.join(uses.dir.path, 'dep.sum')],
        if (extra != null) ...[
          '--source',
          p.join(dep.path, 'lib', 'e.dart'),
          '--uri',
          'package:$packageName/e.dart',
        ],
        '--out',
        p.join(dep.path, 'dep.sum'),
      ],
      outSink: out,
      errSink: out,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );
    expect(code, 0, reason: '$out');
  }

  AnalysisCache newCache() =>
      AnalysisCache(maxBytes: 256 << 20, sessionMinFiles: 1, storeMinInputs: 0);

  test('absoluteInputPath is p.normalize(p.absolute(path))', () {
    final paths = <String>[
      '',
      'a',
      'a/b.dart',
      'bazel-out/k8-fastbuild/bin/x.sum',
      '/abs/x.dart',
      '/',
      '//',
      '//x',
      '/a',
      '/a/',
      '/a//b',
      '/./a',
      '/../a',
      '/a/./b',
      '/a/../b',
      '/a/.',
      '/a/..',
      '/.foo',
      '/a/..foo',
      '/a/b.dart',
      '/a/b...',
      'a//b',
      'a/./b',
      './a',
      '../a',
      'a/../b',
      'a/',
      'a/.',
      'a/..',
      '.',
      '..',
      '...',
      '.hidden/x',
      'a/.b/c',
      'a/..b',
      'a...',
    ];
    // Exhaustively add every string up to length 5 over '/', '.', 'a'.
    const alphabet = ['/', '.', 'a'];
    var frontier = <String>[''];
    for (var len = 1; len <= 5; len++) {
      final next = <String>[];
      for (final prefix in frontier) {
        for (final ch in alphabet) {
          final s = '$prefix$ch';
          next.add(s);
          paths.add(s);
        }
      }
      frontier = next;
    }
    for (final path in paths) {
      for (final cwd in ['/', '/work/root']) {
        // The platform's style: off posix it takes the slow path.
        final ctx = p.Context(current: cwd);
        expect(
          absoluteInputPath(path, cwd),
          ctx.normalize(ctx.absolute(path)),
          reason: '$path in $cwd',
        );
      }
    }
  });

  test('a session answers a body edit, re-resolving only that file', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final _Target t = target('body')..files.addAll(chain('b', 20));
    final _Run first = await runBoth(t, cache);
    expect(first.code, 0, reason: first.printed);
    expect(first.timing, contains('session=new'));

    t.files['f3.dart'] = t.files['f3.dart']!.replaceFirst('+ 1;', '+ 2;');
    final _Run second = await runBoth(t, cache);
    expect(second.timing, contains('session=hit'));
    expect(second.timing, contains('changed=1'));
    expect(second.timing, contains('puts=1'));

    // Nothing changed: nothing is resolved again.
    final _Run third = await runBoth(t, cache);
    expect(third.timing, contains('session=hit'));
    expect(third.timing, contains('changed=0'));
    expect(third.timing, contains('puts=0'));
  });

  test('a session reports a new error and its fix', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final _Target t = target('error')..files.addAll(chain('e', 5));
    expect((await runBoth(t, cache)).code, 0);

    final String clean = t.files['f2.dart']!;
    t.files['f2.dart'] = '$clean\nint broken() => "text";\n';
    final _Run broken = await runBoth(t, cache);
    expect(broken.code, isNot(0));
    expect(broken.printed, contains('return_of_invalid_type'));
    expect(broken.timing, contains('session=hit'));

    // An API edit elsewhere: the error stays.
    t.files['f4.dart'] = '${t.files['f4.dart']!}\nint more() => 1;\n';
    expect((await runBoth(t, cache)).code, isNot(0));

    t.files['f2.dart'] = clean;
    final _Run fixed = await runBoth(t, cache);
    expect(fixed.code, 0, reason: fixed.printed);
    expect(fixed.timing, contains('session=hit'));
  });

  test('a summary session reopens when an own file mentions a pruned closure '
      'package', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final dep = Directory(p.join(tmp.path, 'stub_dep'))
      ..createSync(recursive: true);
    await summarizeDep(dep, 'int answer() => 42;\n');
    final _Target t = target('stub_reopen')
      ..named = true
      ..extraPackages.add('pkg\tdep\t../dep\t3.0\t')
      ..summaries.add(p.join(dep.path, 'dep.sum'))
      ..options =
          'linter:\n'
          '  rules:\n'
          '    depend_on_referenced_packages: true\n'
      ..files['a.dart'] = 'int x() => 1;\n';
    final _Run first = await runBoth(t, cache);
    expect(first.code, 0, reason: first.printed);
    expect(first.timing, contains('session=new'));

    t.files['a.dart'] = "import 'package:dep/d.dart';\nint x() => answer();\n";
    final _Run second = await runBoth(t, cache);
    expect(second.code, 0, reason: second.printed);
    expect(second.printed, isNot(contains('depend_on_referenced_packages')));
    expect(second.timing, contains('reopen=pubspec_stubs'));

    t.files['a.dart'] =
        "import 'package:dep/d.dart';\nint x() => answer() + 1;\n";
    final _Run third = await runBoth(t, cache);
    expect(third.code, 0, reason: third.printed);
    expect(third.timing, contains('session=hit'));
  });

  test('a session answers again after an edit the analyzer throws '
      'on', () async {
    giveSummaryOffsets = false;
    addTearDown(() => giveSummaryOffsets = true);
    for (final fine in [false, true]) {
      for (final throwing in [
        // As it analyzes the library, and as it links it.
        'int f(ArgumentError e) => e.name == null ? 0 : e.name.length;',
        'final f = (ArgumentError e) => e.name == null ? 0 : e.name.length;',
      ]) {
        final cache = AnalysisCache(
          maxBytes: 256 << 20,
          sessionMinFiles: 1,
          storeMinInputs: 0,
          fineDependencies: fine,
        );
        addTearDown(cache.clear);
        final _Target t = target('throws')..files.addAll(chain('h', 5));
        expect((await runBoth(t, cache)).code, 0);

        final String clean = t.files['f2.dart']!;
        t.files['f2.dart'] = '$clean\n$throwing\n';
        final _Run broken = await run(t, cache: cache);
        expect(broken.code, isNot(0));
        expect(broken.printed, contains('the analyzer failed on '));
        expect(broken.timing, contains('reopen=stale'));

        t.files['f2.dart'] = clean;
        expect((await runBoth(t, cache)).code, 0);
      }
    }
  });

  test('with fine-grained dependencies, a session answers API edits as an '
      'uncached run does', () async {
    final cache = AnalysisCache(
      maxBytes: 256 << 20,
      sessionMinFiles: 1,
      storeMinInputs: 0,
      fineDependencies: true,
    );
    addTearDown(cache.clear);
    final _Target t = target('fine')
      ..files.addAll(chain('d', 6))
      ..files['f6.dart'] =
          "import 'f0.dart';\nimport 'f1.dart';\n"
          'int dF6() => dF1() + dF0();\n';
    expect((await runBoth(t, cache)).code, 0);
    final String first = t.files['f0.dart']!;

    // An added declaration no other library uses.
    t.files['f0.dart'] = '$first\nint unused() => 1;\n';
    final _Run added = await runBoth(t, cache);
    expect(added.code, 0, reason: added.printed);
    expect(added.timing, contains('session=hit'));

    // A changed return type the others use.
    t.files['f0.dart'] = first.replaceFirst(
      'int dF0()',
      "String dF0() => '1';\nint dG0()",
    );
    final _Run retyped = await runBoth(t, cache);
    expect(retyped.code, isNot(0));
    expect(retyped.printed, contains('f1.dart'));

    // A renamed declaration the others use.
    t.files['f0.dart'] = first.replaceFirst('dF0()', 'dH0()');
    final _Run renamed = await runBoth(t, cache);
    expect(renamed.code, isNot(0));
    expect(renamed.printed, contains('f6.dart'));

    // An added declaration that makes another library's import ambiguous.
    t.files['f0.dart'] = '$first\nint dF1() => 0;\n';
    final _Run ambiguous = await runBoth(t, cache);
    expect(ambiguous.code, isNot(0));
    expect(ambiguous.printed, contains('ambiguous_import'));

    t.files['f0.dart'] = first;
    final _Run back = await runBoth(t, cache);
    expect(back.code, 0, reason: back.printed);
    expect(back.timing, contains('session=hit'));
  });

  test("with fine-grained dependencies, a session answers a dependency's "
      'API edits as an uncached run does, and keeps what they did not '
      'reach', () async {
    final cache = AnalysisCache(
      maxBytes: 256 << 20,
      sessionMinFiles: 1,
      storeMinInputs: 0,
      fineDependencies: true,
    );
    addTearDown(cache.clear);
    final dep = Directory(p.join(tmp.path, 'fdep'))
      ..createSync(recursive: true);
    const first =
        'int answer() => 42;\n'
        'class Box {\n  int get v => 1;\n}\n';
    await summarizeDep(dep, first);
    final _Target t = target('fuser')
      ..files.addAll(chain('n', 12))
      ..files['u0.dart'] =
          "import 'package:dep/d.dart';\nint uAnswer() => answer();\n"
      ..files['u1.dart'] =
          "import 'package:dep/d.dart';\nint uBox() => Box().v;\n"
      ..files['own.dart'] = 'int other() => 0;\n'
      ..files['u2.dart'] =
          "import 'package:dep/d.dart';\nimport 'own.dart';\n"
          'int uOther() => other() + answer();\n'
      ..summaries.add(p.join(dep.path, 'dep.sum'));
    expect((await runBoth(t, cache)).code, 0);

    // An added declaration no library uses: no library is linked or
    // analyzed again, those that import the dependency included.
    await summarizeDep(dep, '${first}int unused() => 1;\n');
    final _Run added = await runBoth(t, cache);
    expect(added.code, 0, reason: added.printed);
    expect(added.timing, contains('session=swapped'));
    expect(_count(added.timing, 'misses'), 0, reason: added.timing);

    // A changed return type a library uses.
    await summarizeDep(
      dep,
      first.replaceFirst('int answer() => 42', "String answer() => '42'"),
    );
    final _Run retyped = await runBoth(t, cache);
    expect(retyped.code, isNot(0));
    expect(retyped.printed, contains('u0.dart'));

    // A renamed member a library uses.
    await summarizeDep(dep, first.replaceFirst('get v', 'get w'));
    final _Run renamed = await runBoth(t, cache);
    expect(renamed.code, isNot(0));
    expect(renamed.printed, contains('u1.dart'));

    // An added declaration that makes a library's imports ambiguous.
    await summarizeDep(dep, '${first}int other() => 1;\n');
    final _Run ambiguous = await runBoth(t, cache);
    expect(ambiguous.code, isNot(0));
    expect(ambiguous.printed, contains('ambiguous_import'));

    await summarizeDep(dep, first);
    final _Run back = await runBoth(t, cache);
    expect(back.code, 0, reason: back.printed);
  });

  for (final seed in [1, 2, 3]) {
    test('after a dependency edit, the manifests built again and those kept '
        'are the ones building all gives (seed $seed)', () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: true,
      );
      addTearDown(cache.clear);
      final dep = Directory(p.join(tmp.path, 'mdep$seed'))
        ..createSync(recursive: true);
      final Map<String, String> now = {
        for (final MapEntry(:key, :value) in apiEditVariants.entries)
          key: value[0],
        // Libraries no edit reaches, so that few of all are.
        for (var i = 0; i < 24; i++) 'z$i.dart': 'class Z$i {}\n',
      };
      await summarizeLibraries(dep, now);
      final _Target t = target('muser$seed')
        ..files['u.dart'] = _variantsUser
        ..summaries.add(p.join(dep.path, 'dep.sum'))
        ..digests.add(p.join(dep.path, 'dep.digest'));

      Map<Uri, Uint8List>? before;
      var digestBefore = '';
      var partial = 0;
      var full = 0;
      beforeSwapCheckForTesting = (AnalysisDriver driver) {
        final BundleManifests? manifests = bundleManifestsOf[driver];
        if (manifests == null) return;
        final Map<Uri, Uint8List> after = manifests.bytesForTesting;
        final String digest = File(t.digests.single).readAsStringSync();
        if (before case final Map<Uri, Uint8List> from?) {
          if (digest == digestBefore) {
            expect(after, from);
            return;
          }
          final int built = manifests.lastBuilt;
          built < apiEditVariants.length + 24 ? partial++ : full++;
          _expectSameManifests(
            from,
            after,
            manifests.buildAllForTesting(
              driver.libraryContext.elementFactory,
              from,
            ),
          );
        }
        before = after;
        digestBefore = digest;
      };
      addTearDown(() => beforeSwapCheckForTesting = null);
      await runBoth(t, cache);

      final random = Random(seed);
      final List<String> names = apiEditVariants.keys.toList();
      for (var step = 0; step < 30; step++) {
        final edits = <String>[];
        for (var n = random.nextInt(4) == 0 ? 2 : 1; n > 0; n--) {
          final String name = names[random.nextInt(names.length)];
          final List<String> variants = apiEditVariants[name]!;
          now[name] = variants[random.nextInt(variants.length)];
          edits.add('$name: ${now[name]}');
        }
        await summarizeLibraries(dep, now);
        printOnFailure('step $step\n${edits.join('\n')}');
        await runBoth(t, cache);
      }
      expect(partial, greaterThan(5));
      expect(full, greaterThan(0));
    });
  }

  for (final fine in [false, true]) {
    for (final seed in [1, 2]) {
      test('after edits of a dependency and of the sources, a session finds '
          'what an uncached run does (fine-grained dependencies: $fine, '
          'seed $seed)', () async {
        final cache = AnalysisCache(
          maxBytes: 256 << 20,
          sessionMinFiles: 1,
          storeMinInputs: 0,
          fineDependencies: fine,
        );
        addTearDown(cache.clear);
        final dep = Directory(p.join(tmp.path, 'sdep$fine$seed'))
          ..createSync(recursive: true);
        final Map<String, String> now = {
          for (final MapEntry(:key, :value) in apiEditVariants.entries)
            key: value[0],
          for (var i = 0; i < 24; i++) 'z$i.dart': 'class Z$i {}\n',
        };
        await summarizeLibraries(dep, now);
        final _Target t = target('suser$fine$seed')
          ..files.addAll({
            for (final MapEntry(:key, :value) in userEditVariants.entries)
              key: value[0],
            for (var i = 0; i < 12; i++)
              'z$i.dart': "import 'package:dep/z$i.dart';\nZ$i z = Z$i();\n",
          })
          ..summaries.add(p.join(dep.path, 'dep.sum'))
          ..digests.add(p.join(dep.path, 'dep.digest'));
        await runBoth(t, cache);

        final random = Random(seed);
        String edit(
          Map<String, List<String>> variants,
          Map<String, String> of,
        ) {
          final String name = variants.keys.elementAt(
            random.nextInt(variants.length),
          );
          final List<String> texts = variants[name]!;
          of[name] = texts[random.nextInt(texts.length)];
          return '$name: ${of[name]}';
        }

        var few = 0;
        _Sources beforeLast = (libraries: {...now}, files: {...t.files});
        for (var step = 0; step < 30; step++) {
          final edits = <String>[];
          final int kind = random.nextInt(6);
          final _Sources last = (libraries: {...now}, files: {...t.files});
          if (kind == 5) {
            edits.add('undo');
            now.addAll(beforeLast.libraries);
            t.files.addAll(beforeLast.files);
            await summarizeLibraries(dep, now);
          }
          beforeLast = last;
          if (kind < 3) {
            edits.add(edit(apiEditVariants, now));
            await summarizeLibraries(dep, now);
          }
          if (kind > 1 && kind < 5) {
            edits.add(edit(userEditVariants, t.files));
          }
          if (kind == 4) edits.add(edit(userEditVariants, t.files));
          printOnFailure('step $step\n${edits.join('\n')}');
          final _Run r = await runBoth(t, cache);
          if (RegExp(r'\bloaded=(\d+)').firstMatch(r.timing)
              case final RegExpMatch loaded?
              when int.parse(loaded.group(1)!) < t.files.length ~/ 2) {
            few++;
          }
        }
        expect(few, fine ? greaterThan(10) : 0);
      });
    }
  }

  for (final fine in [false, true]) {
    test("the class hierarchy kept by library answers as the analyzer's "
        '(fine-grained dependencies: $fine)', () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: fine,
      );
      addTearDown(cache.clear);
      addTearDown(() => classHierarchyByLibrary = true);
      final _Target t = target('hierarchy$fine')
        ..options = ''
        ..files['i.dart'] =
            'abstract class I<T> {}\n'
            'abstract class J implements I<String> {}\n'
            'mixin M on I<int> {}\n'
        ..files['a.dart'] =
            "import 'i.dart';\nabstract class A implements I<int> {}\n"
        ..files['b.dart'] =
            "import 'a.dart';\nimport 'i.dart';\n"
            'abstract class B extends A implements J {}\n'
        ..files['c.dart'] =
            "import 'a.dart';\nimport 'i.dart';\n"
            'abstract class C extends A with M {}\n'
            'abstract class D extends C implements J {}\n';
      Future<_Run> compare() async {
        classHierarchyByLibrary = true;
        final _Run indexed = await run(t, cache: cache);
        classHierarchyByLibrary = false;
        final _Run analyzers = await run(t);
        classHierarchyByLibrary = true;
        expect(indexed.code, analyzers.code, reason: indexed.printed);
        expect(indexed.printed, analyzers.printed);
        expect(indexed.stamp, analyzers.stamp);
        return indexed;
      }

      final _Run conflicting = await compare();
      expect(conflicting.printed, contains('conflicting_generic_interfaces'));

      // Supertypes change in the library the others extend: the session
      // forgets its classes' hierarchies and computes them again.
      t.files['i.dart'] = t.files['i.dart']!.replaceFirst(
        'J implements I<String>',
        'J implements I<int>',
      );
      final _Run consistent = await compare();
      expect(consistent.code, 0, reason: consistent.printed);
      expect(consistent.timing, contains('session=hit'));

      t.files['a.dart'] = t.files['a.dart']!.replaceFirst('I<int>', 'I<num>');
      final _Run moved = await compare();
      expect(moved.code, isNot(0));
      expect(moved.timing, contains('session=hit'));

      t.files['a.dart'] = t.files['a.dart']!.replaceFirst('I<num>', 'I<int>');
      expect((await compare()).code, 0);
    });
  }

  test('a session reuses the findings of libraries an edit did not reach, '
      'and only those', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final _Target t = target('reuse')..files.addAll(chain('r', 6));
    expect((await runBoth(t, cache)).code, 0);

    // A body edit of the last library: the others are reused.
    t.files['f5.dart'] = t.files['f5.dart']!.replaceFirst('+ 1;', '+ 2;');
    final _Run body = await runBoth(t, cache);
    expect(body.timing, contains('reused=5'));

    // An API edit of the first breaks the second, which is asked again.
    final String first = t.files['f0.dart']!;
    t.files['f0.dart'] = first.replaceFirst('rF0()', 'rG0()');
    final _Run broken = await runBoth(t, cache);
    expect(broken.code, isNot(0));
    expect(broken.printed, contains('f1.dart'));

    // A body edit of the first, the second still broken.
    t.files['f0.dart'] = t.files['f0.dart']!.replaceFirst('=> 1;', '=> 2;');
    expect((await runBoth(t, cache)).code, isNot(0));

    t.files['f0.dart'] = first;
    expect((await runBoth(t, cache)).code, 0);
  });

  test('a session asks again for what an edit refused by the guard '
      'reached', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final _Target t = target('refused')..files.addAll(chain('q', 4));
    expect((await runBoth(t, cache)).code, 0);

    final String third = t.files['f3.dart']!;
    t.files['f0.dart'] = t.files['f0.dart']!.replaceFirst('qF0()', 'qG0()');
    t.files['f3.dart'] = "import 'file:///etc/hosts';\n$third";
    expect((await runBoth(t, cache)).code, isNot(0));

    // Only the refused file changes back: the first's API edit still breaks
    // the second.
    t.files['f3.dart'] = third;
    final _Run broken = await runBoth(t, cache);
    expect(broken.code, isNot(0));
    expect(broken.printed, contains('f1.dart'));
  });

  test("a body edit of a part asks again for its library's files", () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final _Target t = target('part')
      ..files.addAll({
        'lib.dart':
            "part 'part.dart';\n\nint _helper() => 1;\n\nint pub() => 2;\n",
        'part.dart': "part of 'lib.dart';\n\nint usePart() => _helper();\n",
      });
    expect((await runBoth(t, cache)).code, 0);

    t.files['part.dart'] = "part of 'lib.dart';\n\nint usePart() => 3;\n";
    final _Run unused = await runBoth(t, cache);
    expect(unused.printed, contains('unused_element'));
    expect(unused.timing, contains('session=hit'));
  });

  /// Runs a target of [files] in a session with fine-grained dependencies,
  /// after the edits each call gives: of them, or of package `dep`'s `p.dart`
  /// and `q.dart`, each a class with a method `m`, and `x.dart`, whose getter
  /// `o` gives one of the two.
  _Ask indirect(String name, Map<String, String> files) {
    final cache = AnalysisCache(
      maxBytes: 256 << 20,
      sessionMinFiles: 1,
      storeMinInputs: 0,
      fineDependencies: true,
    );
    addTearDown(cache.clear);
    final dep = Directory(p.join(tmp.path, '${name}dep'))
      ..createSync(recursive: true);
    final Map<String, String> libraries = {
      'p.dart': 'class P {\n  int m() => 1;\n}\n',
      'q.dart': 'class Q {\n  int m() => 1;\n}\n',
      'x.dart': _getterOf('P'),
    };
    final _Target t = target(name)
      ..files.addAll(files)
      ..summaries.add(p.join(dep.path, 'dep.sum'))
      ..digests.add(p.join(dep.path, 'dep.digest'));
    return ({libP, libQ, libX, files = const {}}) async {
      libraries.addAll({'p.dart': ?libP, 'q.dart': ?libQ, 'x.dart': ?libX});
      t.files.addAll(files);
      await summarizeLibraries(dep, libraries);
      return await runBoth(t, cache);
    };
  }

  test('after an edit that broke its users is undone, the next one asks for '
      'none of them', () async {
    const hub = 'int h() => 1;\n';
    final _Ask ask = indirect('undone', {
      'h.dart': hub,
      for (var i = 0; i < 4; i++)
        'u$i.dart':
            "import 'h.dart';\nimport 'package:dep/x.dart';\n"
            'int u$i() => h() + o.m();\n',
    });
    expect((await ask()).code, 0);
    expect((await ask(files: {'h.dart': "String h() => '';\n"})).code, 1);
    expect((await ask(files: {'h.dart': hub})).code, 0);
    _Run asked = await ask(files: {'h.dart': '${hub}int more() => 1;\n'});
    expect(_count(asked.timing, 'affected'), 1);

    // Also when another library they use changed before it was undone.
    const more = '${hub}int more() => 1;\n';
    expect((await ask(files: {'h.dart': 'bool h() => true;\n'})).code, 1);
    expect((await ask(files: {'h.dart': 'num? h() => 1;\n'})).code, 1);
    await ask(libP: 'class P {\n  int m() => 1;\n}\nint unused() => 1;\n');
    final _Run undone = await ask(files: {'h.dart': more});
    expect(undone.code, 0);
    expect(_count(undone.timing, 'misses'), 0);
    asked = await ask(files: {'h.dart': '${hub}int other() => 1;\n'});
    expect(_count(asked.timing, 'affected'), 1);
  });

  test('a session answers when a library becomes a part of one that does not '
      'include it, and one again', () async {
    const library = 'int part() => 1;\n';
    const part = "part of 'own.dart';\nint part() => 1;\n";
    final _Ask ask = indirect('lonely', {
      'own.dart': 'int own() => 1;\n',
      'part.dart': library,
    });
    expect((await ask()).code, 0);
    for (var i = 0; i < 2; i++) {
      await ask(files: {'part.dart': part});
      expect((await ask(files: {'part.dart': library})).code, 0);
    }
  });

  test('a session asks again for findings made from what requirements do '
      'not say', () async {
    final _Ask ask = indirect('opaque', {
      'u.dart': "import 'package:dep/x.dart';\nint u() => o.m();\n",
    });
    expect((await ask()).code, 0);
    const unused = 'class P {\n  int m() => 1;\n}\nint unused() => 1;\n';
    // What it uses is the same, so it is not asked.
    expect(_count((await ask(libP: unused)).timing, 'affected'), 0);

    // As a lint would that reads the fragments of a declaration.
    testFineAfterLibraryAnalyzerHook = (units) {
      for (final unit in units) {
        for (final LibraryImportImpl import
            in unit.declaredFragment!.libraryImports) {
          import.importedLibrary!.getGetter('o')?.firstFragment;
        }
      }
    };
    addTearDown(() => testFineAfterLibraryAnalyzerHook = null);
    const user = "import 'package:dep/x.dart';\nint u() => o.m() + 1;\n";
    await ask(files: {'u.dart': user});
    final _Run asked = await ask(libP: 'class P {\n  int m() => 1;\n}\n');
    expect(_count(asked.timing, 'affected'), 1);
  });

  test('a session asks again for findings the analyzer gave back from an '
      'earlier state of the dependency', () async {
    final _Ask ask = indirect('again', {
      'u.dart': "import 'package:dep/x.dart';\nint u() => o.m();\n",
    });
    expect((await ask()).code, 0);
    expect((await ask(libX: _getterOf('Q'))).code, 0);
    // The findings of the first request, by their old key, while the
    // requirements stored last are those of the second.
    expect((await ask(libX: _getterOf('P'))).code, 0);
    final _Run broken = await ask(libP: 'class P {\n  num m() => 1;\n}\n');
    expect(broken.printed, contains('return_of_invalid_type'));
  });

  test('a session links again a cycle that an edit made what it was before a '
      "dependency's", () async {
    const alone = 'int a() => 1;\n';
    final _Ask ask = indirect('ring', {
      'a.dart': alone,
      'b.dart':
          // Without using it, or b.dart would be asked after a.dart's edits.
          "import 'package:dep/x.dart';\n"
          '// ignore: unused_import\n'
          "import 'a.dart' as a;\n"
          'final v = o.m();\nint b() => 1;\n',
      'u.dart': "import 'b.dart';\nint u() => v;\n",
    });
    expect((await ask()).code, 0);
    const ring = "import 'b.dart';\nint a() => 1;\nint c() => b();\n";
    expect((await ask(files: {'a.dart': ring})).code, 0);
    expect((await ask(libX: _getterOf('Q'))).code, 0);
    expect((await ask(files: {'a.dart': alone})).code, 0);
    final _Run broken = await ask(libQ: 'class Q {\n  num m() => 1;\n}\n');
    expect(broken.printed, contains('return_of_invalid_type'));
  });

  for (final fine in [false, true]) {
    test('a part is asked again when an edit reaches its library '
        '(fine-grained dependencies: $fine)', () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: fine,
      );
      addTearDown(cache.clear);
      final _Target t = target('reached$fine')
        ..files.addAll({
          'used.dart': 'int used() => 1;\n',
          'lib.dart': "import 'used.dart';\n\npart 'part.dart';\n",
          'part.dart': "part of 'lib.dart';\n\nint use() => used();\n",
        });
      expect((await runBoth(t, cache)).code, 0);
      t.files['used.dart'] = 'num used() => 1;\n';
      final _Run broken = await runBoth(t, cache);
      expect(broken.printed, contains('part.dart:3:14'));
      expect(broken.timing, contains('session=hit'));
    });
  }

  for (final fine in [false, true]) {
    test('a library that includes a file that is no part of it is asked again '
        'when that file changes what it is (fine-grained dependencies: '
        '$fine)', () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: fine,
      );
      addTearDown(cache.clear);
      const other = "part of 'own.dart';\n\nint f() => 1;\n";
      final _Target t = target('included$fine')
        ..files.addAll({
          'own.dart': 'int own() => 1;\n',
          'lib.dart': "part 'file.dart';\n\nint g() => 1;\n",
          'file.dart': other,
        });
      expect(
        (await runBoth(t, cache)).printed,
        contains('part_of_different_library'),
      );
      t.files['file.dart'] = 'int f() => 1;\n';
      final _Run library = await runBoth(t, cache);
      expect(library.printed, contains('part_of_non_part'));
      expect(library.timing, contains('session=hit'));
      t.files['file.dart'] = other;
      expect(
        (await runBoth(t, cache)).printed,
        contains('part_of_different_library'),
      );
    });
  }

  group('letting go of what was loaded', () {
    /// Runs [t] in a worker that lets go when [now] says so, in one that never
    /// does, and without a store. All find the same, and the first asks the
    /// analyzer about no file the second does not ask about, and with [exact]
    /// about the same: else the second may ask about more, as the analyzer
    /// notes more requirements of elements it has just read.
    Future<_Run> runLettingGo(
      _Target t,
      ({AnalysisCache going, AnalysisCache staying}) caches, {
      bool Function() now = _always,
      bool exact = true,
      bool lost = false,
    }) async {
      addTearDown(() => letGoForTesting = null);
      addTearDown(() => askingForTesting = null);
      final asked = <String>{};
      final askedStaying = <String>{};
      letGoForTesting = now;
      askingForTesting = (path) => asked.add(p.basename(path));
      final _Run going = await run(t, cache: caches.going);
      letGoForTesting = _never;
      askingForTesting = (path) => askedStaying.add(p.basename(path));
      final _Run staying = await run(t, cache: caches.staying);
      askingForTesting = null;
      final _Run fresh = await run(t);
      for (final other in [staying, fresh]) {
        expect(
          going.code,
          other.code,
          reason: '${going.timing}\n${going.printed}\n${other.printed}',
        );
        expect(going.printed, other.printed);
        expect(going.stamp, other.stamp);
      }
      List<String?> facts(_Run of) => [
        for (final RegExpMatch fact in RegExp(
          r'\b(session|reopen|checked|affected|loaded|reused)=\S+(?<!\dms)(?= |$)',
        ).allMatches(of.timing))
          fact[0],
      ];
      // Answered once more, it asked about every file.
      if (!lost && !going.timing.contains('again=without-store')) {
        expect(
          asked.difference(askedStaying),
          isEmpty,
          reason: '${going.timing}\n${staying.timing}',
        );
      }
      if (exact) {
        expect(going.timing, isNot(contains(RegExp('linked_again=[1-9]'))));
        expect(asked, askedStaying);
        expect(
          facts(going),
          facts(staying),
          reason: '${going.timing}\n${staying.timing}',
        );
      }
      expect(staying.timing, isNot(contains('let_go')));
      return going;
    }

    ({AnalysisCache going, AnalysisCache staying}) newCaches({
      required bool fine,
      DiskTier? disk,
      int sessionMinFiles = 1,
    }) {
      AnalysisCache cache(DiskTier? disk) {
        final cache = AnalysisCache(
          maxBytes: 256 << 20,
          sessionMinFiles: sessionMinFiles,
          storeMinInputs: 0,
          fineDependencies: fine,
          disk: disk,
        );
        addTearDown(cache.clear);
        return cache;
      }

      return (going: cache(disk), staying: cache(null));
    }

    for (final fine in [false, true]) {
      test(
        'finds what an edit reaches (fine-grained dependencies: $fine)',
        timeout: _long,
        () async {
          final dep = Directory(p.join(tmp.path, 'gdep$fine'))
            ..createSync(recursive: true);
          await summarizeDep(dep, 'int answer() => 42;\n');
          final _Target t = target('going$fine')
            ..files.addAll({
              'a.dart': 'class A {\n  int m() => 1;\n}\n',
              'b.dart': "import 'a.dart';\nclass B extends A {}\n",
              'c.dart': "import 'b.dart';\nint c(B b) => b.m();\n",
              'ring1.dart': "import 'ring2.dart';\nclass R1 {\n  R2? r;\n}\n",
              'ring2.dart':
                  "import 'ring1.dart';\nclass R2 {\n  int n() => 1;\n}\n"
                  'int ring(R1 r) => r.r!.n();\n',
              'ring_use.dart':
                  "import 'ring1.dart';\nint ringUse(R1 r) => r.r!.n();\n",
              'mix.dart': 'mixin Mx {\n  int x() => 1;\n}\n',
              'mix_use.dart':
                  "import 'mix.dart';\nclass App with Mx {}\n"
                  'int mixUse() => App().x();\n',
              'note.dart':
                  'class Note {\n  const Note(this.of);\n  final int of;\n}\n',
              'value.dart': 'const value = 1;\n',
              'noted.dart':
                  "import 'note.dart';\nimport 'value.dart';\n"
                  '@Note(value)\nint noted() => 1;\n',
              'lib.dart': "part 'part.dart';\n",
              'part.dart': "part of 'lib.dart';\n\nint inPart() => 1;\n",
              'part_use.dart':
                  "import 'lib.dart';\nint partUse() => inPart();\n",
              // Read back by way of the files of the library, as it names an
              // import prefix.
              'named.dart':
                  "import 'note.dart' as n;\nimport 'value.dart' as v;\n"
                  'const named = v.value;\n'
                  '@n.Note(v.value)\nint notedToo() => 1;\n',
              'named_use.dart':
                  "import 'named.dart';\nimport 'a.dart';\n"
                  'class Has {\n  const Has(this.it);\n  final int it;\n}\n'
                  'const has = Has(named);\n'
                  'int namedUse(A a) => notedToo() + has.it;\n',
              'dep_use.dart':
                  "import 'package:dep/d.dart';\nint depUse() => answer();\n",
            })
            ..summaries.add(p.join(dep.path, 'dep.sum'));
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine);
          final _Run opened = await runLettingGo(t, caches);
          expect(opened.code, 0, reason: opened.printed);
          // While loading, at the end of that, and while checking.
          expect(
            _count(opened.timing, 'let_go'),
            greaterThan(t.files.length),
            reason: opened.timing,
          );

          for (final (String file, String from, String to, String broken) in [
            ('a.dart', 'int m()', 'num m()', 'c.dart'),
            ('ring2.dart', 'int n() => 1', "String n() => ''", 'ring_use.dart'),
            ('mix.dart', 'int x()', 'num x()', 'mix_use.dart'),
            ('value.dart', '= 1', "= ''", 'noted.dart'),
            ('value.dart', '= 1', "= ''", 'named_use.dart'),
            ('part.dart', 'int inPart()', 'num inPart()', 'part_use.dart'),
          ]) {
            final String text = t.files[file]!;
            t.files[file] = text.replaceFirst(from, to);
            final _Run r = await runLettingGo(t, caches);
            expect(r.printed, contains(broken), reason: file);
            expect(r.timing, contains('session=hit'));
            t.files[file] = text;
            final _Run undone = await runLettingGo(t, caches);
            expect(undone.code, 0, reason: undone.printed);
          }

          // A member nobody uses reaches nobody but its own library.
          final String a = t.files['a.dart']!;
          t.files['a.dart'] = a.replaceFirst(
            'int m()',
            'int n() => 2;\n  int m()',
          );
          final _Run added = await runLettingGo(t, caches);
          expect(added.code, 0, reason: added.printed);
          if (fine) expect(_count(added.timing, 'affected'), lessThan(3));
          t.files['a.dart'] = a;
          await runLettingGo(t, caches);

          await summarizeDep(dep, "String answer() => '42';\n");
          final _Run swapped = await runLettingGo(t, caches);
          expect(swapped.printed, contains('dep_use.dart'));
          // The bundles as they are now, also after letting go of them.
          expect(swapped.timing, contains('session=swapped'));
          expect(swapped.timing, contains('let_go'));
          t.files['c.dart'] = '${t.files['c.dart']}int more() => 1;\n';
          final _Run after = await runLettingGo(t, caches);
          expect(after.printed, contains('dep_use.dart'));
          expect(after.timing, contains('session=hit'));
          await summarizeDep(dep, 'int answer() => 42;\n');
          expect((await runLettingGo(t, caches)).code, 0);

          // A new file gives a name a second meaning.
          t.files['late_use.dart'] =
              "import 'a.dart';\nimport 'late.dart';\nA? late() => null;\n";
          expect(
            (await runLettingGo(t, caches)).printed,
            contains('uri_does_not_exist'),
          );
          t.files['late.dart'] = 'class A {}\n';
          expect(
            (await runLettingGo(t, caches)).printed,
            contains('ambiguous_import'),
          );
        },
      );
    }

    for (final fine in [false, true]) {
      test(
        'finds what an edit means for a constant that names an import prefix '
        '(fine-grained dependencies: $fine)',
        timeout: _long,
        () async {
          final _Target t = target('gprefix$fine')
            ..files.addAll({
              for (final MapEntry(:key, :value) in _prefixEditVariants.entries)
                key: value[0],
            });
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine);
          await runLettingGo(t, caches, exact: false);
          final printed = <String>{};
          // Answered once more without the store, it has no session after that.
          var lost = false;
          for (final MapEntry(key: file, value: texts)
              in _prefixEditVariants.entries) {
            for (final String text in [...texts, texts.first]) {
              t.files[file] = text;
              printOnFailure('$file: $text');
              final _Run r = await runLettingGo(
                t,
                caches,
                exact: false,
                lost: lost,
              );
              lost = r.timing.contains('again=without-store');
              printed.add(r.printed);
            }
          }
          // They do mean something.
          expect(printed.length, greaterThan(8));

          // No note tells that an import was deferred. A user checked while it
          // was, in a worker that let go, is checked again after that.
          t.files['named.dart'] =
              "import 'named1.dart' deferred as p;\n$_named";
          t.files['named_user.dart'] = '$_namedUser// Another.\n';
          await runLettingGo(t, caches, exact: false, lost: lost);
          t.files['named.dart'] = _prefixEditVariants['named.dart']!.first;
          letGoForTesting = _always;
          final _Run undone = await run(t, cache: caches.going);
          letGoForTesting = null;
          expect(undone.printed, (await run(t)).printed);
        },
      );
    }

    for (final fine in [false, true]) {
      test(
        'finds what a constant that is an error means elsewhere, where only '
        'that is shown (fine-grained dependencies: $fine)',
        timeout: _long,
        () async {
          final name = 'gbroken$fine';
          final first =
              '// ignore_for_file: ${_brokenConstantCodes.join(', ')}\n';
          final _Target t = target(name)
            ..files.addAll({
              'named1.dart': _prefixEditVariants['named1.dart']![0],
              'named2.dart': _prefixEditVariants['named2.dart']![0],
              for (final (int i, String constant)
                  in _brokenConstants.indexed) ...{
                'a$i.dart': '$first$constant\n',
                'b$i.dart': "import 'a$i.dart';\n$_constantUser",
              },
            });
          final disk = DiskTier(
            p.join(tmp.path, '${name}_disk'),
            maxBytes: 256 << 20,
          );
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine, disk: disk);
          Future<void> check(String step) async {
            printOnFailure(step);
            final _Run r = await runLettingGo(
              t,
              caches,
              exact: false,
              lost: true,
            );
            expect(r.printed, isNot(contains('the analyzer failed on')));
            if (step != 'put right') {
              expect(r.printed, contains('const_eval_throws_exception'));
            }
            // Another worker finds the same with what this one stored.
            await disk.flush();
            final AnalysisCache other = newCaches(fine: fine, disk: disk).going;
            expect((await run(t, cache: other)).printed, r.printed);
          }

          await check('new');
          final Map<String, String> before = {...t.files};
          for (var i = 0; i < _brokenConstants.length; i++) {
            t.files['b$i.dart'] = '${t.files['b$i.dart']}int more() => 1;\n';
          }
          await check('its users edited');
          for (var i = 0; i < _brokenConstants.length; i++) {
            t.files['a$i.dart'] = '${first}const Object v = 1;\n';
          }
          await check('put right');
          for (var i = 0; i < _brokenConstants.length; i++) {
            t.files['a$i.dart'] = before['a$i.dart']!;
          }
          await check('broken again');
        },
      );
    }

    // Nothing keeps the project open here, so Bazel is told what was not read.
    for (final disk in [false, true]) {
      test(
        'counts a dependency read before as used (on disk: $disk)',
        () async {
          final used = Directory(p.join(tmp.path, 'gused$disk'))
            ..createSync(recursive: true);
          final unused = Directory(p.join(tmp.path, 'gunused$disk'))
            ..createSync(recursive: true);
          // Only the check of a body reads this one.
          final base = Directory(p.join(tmp.path, 'gbase$disk'))
            ..createSync(recursive: true);
          await summarizeDep(
            base,
            'class Base {\n  int m() => 1;\n}\n',
            packageName: 'base',
          );
          await summarizeDep(
            used,
            "import 'package:base/d.dart';\nclass Dep extends Base {}\n",
            uses: (name: 'base', dir: base),
          );
          await summarizeDep(
            unused,
            'int no() => 7;\n',
            packageName: 'unused_dep',
          );
          final String list = p.join(tmp.path, 'gone$disk.unused');
          final _Target t = target('gone$disk')
            ..files.addAll({
              'a.dart': "import 'package:dep/d.dart';\nint a() => Dep().m();\n",
              for (var i = 0; i < 4; i++) 'b$i.dart': 'int b$i() => $i;\n',
            })
            ..summaries.addAll([
              p.join(used.path, 'dep.sum'),
              p.join(base.path, 'dep.sum'),
              p.join(unused.path, 'dep.sum'),
            ])
            ..unusedOut = list;
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(
                fine: false,
                sessionMinFiles: 100,
                disk: disk
                    ? DiskTier(
                        p.join(tmp.path, 'gone_disk'),
                        maxBytes: 64 << 20,
                      )
                    : null,
              );
          Future<List<String>> ask({required bool lettingGo}) async {
            letGoForTesting = lettingGo ? _always : _never;
            addTearDown(() => letGoForTesting = null);
            final _Run r = await run(t, cache: caches.going);
            expect(r.timing.contains('let_go'), lettingGo);
            return File(list).readAsLinesSync();
          }

          for (final lettingGo in [true, false, true]) {
            // The findings of `a.dart` are from the store after the first.
            t.files['b1.dart'] = 'int b1() => ${lettingGo ? 1 : 2};\n';
            expect(
              await ask(lettingGo: lettingGo),
              isNot(anyElement(isIn(t.summaries.take(2)))),
              reason: '$lettingGo',
            );
          }
        },
      );
    }

    for (final fine in [false, true]) {
      test('waits until what was linked is on disk '
          '(fine-grained dependencies: $fine)', () async {
        final _Target t = target('gdisk$fine')..files.addAll(chain('w', 20));
        final ({AnalysisCache going, AnalysisCache staying}) caches = newCaches(
          fine: fine,
          disk: DiskTier(
            p.join(tmp.path, 'gdisk_store$fine'),
            maxBytes: 64 << 20,
          ),
        );
        // As when the cycles are too large for what is kept in memory.
        final _Run r = await runLettingGo(
          t,
          caches,
          now: () {
            caches.going.store.evictCold();
            return true;
          },
        );
        expect(_count(r.timing, 'let_go'), greaterThan(20));
        expect(_count(r.timing, 'linked_again'), 0);
      });

      test('links again what the store lost '
          '(fine-grained dependencies: $fine)', () async {
        final _Target t = target('glost$fine')
          ..files.addAll({
            ...chain('l', 6),
            'big.dart':
                'enum Big { ${[for (var i = 0; i < 400; i++) 'v$i'].join(', ')} }\n',
          });
        final ({AnalysisCache going, AnalysisCache staying}) caches = newCaches(
          fine: fine,
        );
        bool lose() {
          caches.going.store.clear();
          return true;
        }

        for (final edit in ['', 'int more() => 1;', 'int f(String s) => s;']) {
          t.files['f0.dart'] = '${t.files['f0.dart']}\n$edit\n';
          final _Run r = await runLettingGo(
            t,
            caches,
            now: lose,
            exact: false,
            lost: true,
          );
          if (edit.isEmpty) {
            expect(_count(r.timing, 'linked_again'), greaterThan(0));
          }
        }
      });
    }

    test('stops when the store lost a large cycle', () {
      final store = SaltedByteStore(AnalysisByteCache(maxBytes: 1), 'salt');
      final letting = LettingGo(
        mb: 1,
        store: store,
        replaceContexts: _always,
        held: () => 0,
      );
      letGoForTesting = _always;
      addTearDown(() => letGoForTesting = null);
      final large = Uint8List(17 << 20);
      store
        ..putGet('a.linked', large)
        ..putGet('b.linked', large)
        ..putGet('c.linked', Uint8List(9))
        ..putGet('c.linked', Uint8List(9));
      expect(letting.due(1), isTrue);
      store.putGet('a.linked', large);
      expect(letting.due(1), isFalse);
    });

    test('measures the process only where there is much source', () async {
      var measured = 0;
      int held = 200 << 20;
      var replaced = 0;
      final letting = LettingGo(
        mb: 700,
        store: SaltedByteStore(AnalysisByteCache(maxBytes: 1 << 20), 'salt'),
        replaceContexts: () {
          replaced++;
          return true;
        },
        held: () {
          measured++;
          return held;
        },
      );
      measured = 0;
      held = 5000 << 20;
      for (var i = 0; i < 7; i++) {
        expect(letting.due(1 << 20), isFalse);
      }
      expect(measured, 0);
      held = 900 << 20;
      expect(letting.due(1 << 20), isFalse);
      held = 901 << 20;
      expect(letting.due(1000), isFalse, reason: 'measured just now');
      expect(measured, 1);
      expect(letting.due(1 << 20), isTrue);
      held = 300 << 20;
      await letting.letGo();
      expect((replaced, letting.count), (1, 1));
      held = 1001 << 20;
      expect(letting.due(7 << 20), isFalse);
      expect(letting.due(1 << 20), isTrue);
      held = 1000 << 20;
      expect(letting.due(0, atEnd: true), isFalse);
      held = 1001 << 20;
      expect(letting.due(0, atEnd: true), isTrue);
    });

    test('does not hide a library context the driver made itself', () async {
      final dep = Directory(p.join(tmp.path, 'gown'))
        ..createSync(recursive: true);
      await summarizeDep(dep, 'int answer() => 42;\n');
      final _Target t = target('gown_user')
        ..files.addAll({
          ...chain('g', 3),
          'u.dart': "import 'package:dep/d.dart';\nint u() => answer();\n",
        })
        ..summaries.add(p.join(dep.path, 'dep.sum'));
      final AnalysisCache cache = newCache();
      addTearDown(cache.clear);
      expect((await run(t, cache: cache)).code, 0);
      await summarizeDep(dep, "String answer() => '42';\n");
      expect((await run(t, cache: cache)).printed, contains('u.dart'));

      late final AnalysisDriver driver;
      beforeSwapCheckForTesting = (of) => driver = of;
      addTearDown(() => beforeSwapCheckForTesting = null);
      t.files['f1.dart'] = '${t.files['f1.dart']}\nint more() => 1;\n';
      expect((await run(t, cache: cache)).timing, contains('session=hit'));
      beforeSwapCheckForTesting = null;

      // The new context has the bundles of the first request.
      var made = false;
      letGoForTesting = () {
        if (!made) driver.clearLibraryContext();
        return made = true;
      };
      addTearDown(() => letGoForTesting = null);
      t.files['f0.dart'] = '${t.files['f0.dart']}\nint more() => 1;\n';
      final _Run r = await runBoth(t, cache);
      expect(made, isTrue);
      expect(r.timing, contains('reopen=stale'));
      expect(r.printed, contains('u.dart'));
    });

    for (final fine in [false, true]) {
      for (final seed in [1, 2, 3]) {
        test(
          'finds what any edits reach (fine-grained dependencies: $fine, '
          'seed $seed)',
          timeout: _long,
          () async {
            final random = Random(seed);
            final dep = Directory(p.join(tmp.path, 'grandom$fine$seed'))
              ..createSync(recursive: true);
            final Map<String, String> now = {
              for (final MapEntry(:key, :value) in apiEditVariants.entries)
                key: value[0],
              'q.dart': _supertypeVariants[0],
            };
            await summarizeLibraries(dep, now);
            final _Target t = target('grandom_user$fine$seed')
              ..files.addAll({
                for (final MapEntry(:key, :value) in userEditVariants.entries)
                  key: value[0],
                for (final MapEntry(:key, :value)
                    in _inheritanceEditVariants.entries.followedBy(
                      _prefixEditVariants.entries,
                    ))
                  key: value[0],
                for (var i = 0; i < 6; i++) 'z$i.dart': 'class Z$i {}\n',
              })
              ..summaries.add(p.join(dep.path, 'dep.sum'))
              ..digests.add(p.join(dep.path, 'dep.digest'));
            final ({AnalysisCache going, AnalysisCache staying}) caches =
                newCaches(
                  fine: fine,
                  disk: seed == 3
                      ? DiskTier(
                          p.join(tmp.path, 'grandom_disk$fine'),
                          maxBytes: 64 << 20,
                        )
                      : null,
                );
            // The first after every file, the others now and then.
            bool letGo() => seed == 1 || random.nextInt(4) == 0;
            final int steps =
                int.tryParse(Platform.environment['RDF_EDIT_STEPS'] ?? '') ??
                12;
            for (var step = 0; step <= steps; step++) {
              final edits = <String>[];
              void edit(
                Map<String, List<String>> variants,
                Map<String, String> of,
              ) {
                final String name = variants.keys.elementAt(
                  random.nextInt(variants.length),
                );
                final List<String> texts = variants[name]!;
                of[name] = texts[random.nextInt(texts.length)];
                edits.add('$name: ${of[name]}');
              }

              if (step > 0) {
                switch (random.nextInt(11)) {
                  case 0:
                    edit(apiEditVariants, now);
                    await summarizeLibraries(dep, now);
                  case 1:
                    // Another list of files, so another session.
                    final name = 'z${random.nextInt(6)}.dart';
                    edits.add(name);
                    if (t.files.remove(name) == null) {
                      t.files[name] = 'class Base {}\n';
                    }
                  case 2:
                    edit(userEditVariants, t.files);
                    edit(userEditVariants, t.files);
                  case 3 || 4 || 5:
                    edit(_inheritanceEditVariants, t.files);
                  case 6 || 7:
                    edit(_prefixEditVariants, t.files);
                  case 8:
                    edit({'q.dart': _supertypeVariants}, now);
                    await summarizeLibraries(dep, now);
                  default:
                    edit(userEditVariants, t.files);
                }
              }
              printOnFailure('step $step\n${edits.join('\n')}');
              await runLettingGo(t, caches, now: letGo, exact: false);
            }
          },
        );
      }
    }
  });

  // What the check of a class finds of its supertypes, which it does not ask
  // for by name: where they are, and how they get to it.
  for (final fine in [false, true]) {
    for (final fromDep in [false, true]) {
      test(
        'finds what an edit of a supertype means for the classes below it '
        '(fine-grained dependencies: $fine, in a dependency: $fromDep)',
        timeout: _long,
        () async {
          final cache = AnalysisCache(
            maxBytes: 256 << 20,
            sessionMinFiles: 1,
            storeMinInputs: 0,
            fineDependencies: fine,
          );
          addTearDown(cache.clear);
          final goingCache = AnalysisCache(
            maxBytes: 256 << 20,
            sessionMinFiles: 1,
            storeMinInputs: 0,
            fineDependencies: fine,
          );
          addTearDown(goingCache.clear);
          addTearDown(() => letGoForTesting = null);
          final dep = Directory(p.join(tmp.path, 'super$fine$fromDep'))
            ..createSync(recursive: true);
          final q = "import '${fromDep ? 'package:dep/' : ''}q.dart';\n";
          const own = 'mixin P {\n  int m() => 1;\n}\n';
          final _Target t = target('super_user$fine$fromDep')
            ..options =
                'linter:\n  rules:\n    - annotate_overrides\n'
                '    - avoid_renaming_method_parameters\n'
                '    - unnecessary_overrides\n'
            ..files.addAll({
              for (final (int i, String shape) in _shapesBelow.indexed)
                'shape$i.dart': '$q$own$shape\n',
              'mid.dart': '${q}abstract class Mid implements Q {}\n',
              'mid_conflict.dart':
                  '$q${own}abstract class Conflict implements P, Q {}\n',
              'below_mid.dart':
                  "import 'mid.dart';\nimport 'mid_conflict.dart';\n$own"
                  'abstract class A implements P, Mid {}\n'
                  'class B extends Mid {}\nabstract class C extends Conflict {}\n'
                  'abstract class D implements Conflict {}\n',
              // Asks for a class elsewhere that is made of one of its own.
              'ring1.dart':
                  "import 'ring2.dart';\n$q"
                  'void f(Below b, Lowest l) {\n  b.k();\n  l.k();\n}\n'
                  '${own}abstract class A implements P, Q {}\n'
                  'class C implements Below {\n  @override\n'
                  '  int k() => 1;\n}\n'
                  'abstract class Again extends Between {}\n',
              'ring2.dart':
                  "import 'ring1.dart';\nabstract class Below extends A {\n"
                  '  int k() => 1;\n}\n'
                  'abstract class Between extends A {}\n'
                  'abstract class Lowest extends Again {\n'
                  '  int k() => 1;\n}\n',
              'loop1.dart':
                  "import 'loop2.dart';\n${q}class A extends B implements Q {}\n",
              'loop2.dart': "import 'loop1.dart';\nclass B extends A {\n  int m() => 1;\n}\n",
              'whole.dart': "${q}part 'part.dart';\n$own",
              'part.dart':
                  "part of 'whole.dart';\n\nabstract class A implements P, Q {}\n"
                  'class B implements Q {}\n',
            });
          if (fromDep) {
            t
              ..summaries.add(p.join(dep.path, 'dep.sum'))
              ..digests.add(p.join(dep.path, 'dep.digest'));
          }
          for (final (int step, String text) in _supertypeVariants.indexed) {
            printOnFailure('step $step: $text');
            if (fromDep) {
              await summarizeLibraries(dep, {'q.dart': text});
            } else {
              t.files['q.dart'] = text;
            }
            final _Run r = await runBoth(t, cache);
            if (step > 0 && fine) {
              expect(r.timing, matches('session=(hit|swapped)'));
            }
            letGoForTesting = _always;
            final _Run going = await run(t, cache: goingCache);
            letGoForTesting = null;
            expect(going.printed, r.printed);
            expect(going.timing, contains('let_go'));
          }
        },
      );
    }
  }

  test('a session checks a changed file against the guard again, and keeps '
      'failing until it is fixed', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final _Target t = target('guard')..files.addAll(chain('g', 5));
    expect((await runBoth(t, cache)).code, 0);

    final String clean = t.files['f1.dart']!;
    t.files['f1.dart'] = "import '../../../../../../host.dart';\n$clean";
    final _Run refused = await runBoth(t, cache);
    expect(refused.code, isNot(0));
    expect(refused.printed, contains('is not a declared input'));
    // The message names the request's project, not the session's, spelled
    // with `/` as guard findings are on every platform.
    expect(refused.printed, contains(t.project.replaceAll(r'\', '/')));

    // Another file changes; the refused one did not.
    t.files['f3.dart'] = t.files['f3.dart']!.replaceFirst('+ 1;', '+ 3;');
    final _Run still = await runBoth(t, cache);
    expect(still.code, isNot(0));
    expect(still.timing, contains('session=hit'));

    t.files['f1.dart'] = clean;
    expect((await runBoth(t, cache)).code, 0);
  });

  test(
    'a changed input that is not a staged Dart file opens a new session',
    () async {
      final AnalysisCache cache = newCache();
      addTearDown(cache.clear);
      final _Target t = target('options')..files.addAll(chain('o', 3));
      t.files['f0.dart'] = "void log() { print('x'); }\n";
      final _Run linted = await runBoth(t, cache);
      expect(linted.printed, contains('avoid_print'));

      t.options = 'linter:\n  rules: []\n';
      final _Run unlinted = await runBoth(t, cache);
      expect(unlinted.printed, isNot(contains('avoid_print')));
      expect(unlinted.timing, contains('reopen=changed:analysis_options.yaml'));
      expect(unlinted.timing, contains('session=new'));
    },
  );

  test('a changed dependency summary is swapped into the session, or opens a '
      'new context on the same tree when its libraries changed', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final dep = Directory(p.join(tmp.path, 'dep'))..createSync(recursive: true);
    Future<void> summarize(String text) => summarizeDep(dep, text);

    await summarize('int answer() => 42;\n');
    final _Target t = target('user')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..summaries.add(p.join(dep.path, 'dep.sum'));
    expect((await runBoth(t, cache)).code, 0);

    await summarize('int question() => 42;\n');
    final _Run after = await runBoth(t, cache);
    expect(after.code, isNot(0));
    expect(after.printed, contains('undefined_function'));
    expect(after.timing, contains('swap=changed:dep.sum'));
    expect(after.timing, contains('session=swapped'));

    // The session answers the next edit.
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nint use() => question();\n";
    final _Run fixed = await runBoth(t, cache);
    expect(fixed.code, 0, reason: fixed.printed);
    expect(fixed.timing, contains('session=hit'));

    // A summary and an own file change together: the new context reads
    // the own file again, not what the session read before.
    await summarize('int question() => 42;\nint answer() => 7;\n');
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\n"
        'int use() => answer() + question();\n'
        'String bad() => use();\n';
    final _Run both = await runBoth(t, cache);
    expect(both.printed, contains('return_of_invalid_type'));
    expect(both.timing, contains('session=swapped'));

    // A summary and an own file change together; the own file is refused.
    await summarize('int answer() => 42;\n');
    t.files['u.dart'] =
        "import '../../../../../../host.dart';\n"
        "import 'package:dep/d.dart';\nint use() => answer();\n";
    final _Run refused = await runBoth(t, cache);
    expect(refused.code, isNot(0));
    expect(refused.printed, contains('is not a declared input'));

    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nint use() => answer();\n";
    expect((await runBoth(t, cache)).code, 0);

    // A summary that gained a library opens a new context, which resolves
    // an import of it.
    await summarizeDep(
      dep,
      'int answer() => 7;\n',
      extra: 'int more() => 1;\n',
    );
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nimport 'package:dep/e.dart';\n"
        'int use() => answer() + more();\n';
    final _Run grown = await runBoth(t, cache);
    expect(grown.code, 0, reason: grown.printed);
    expect(grown.timing, contains('relink=changed:dep.sum'));
    expect(grown.timing, contains('session=relinked'));

    // A library context the driver makes itself during a request reads
    // the bundles it was opened with: the request is answered anew.
    await summarizeDep(
      dep,
      'String answer() => "7";\n',
      extra: 'int more() => 1;\n',
    );
    final _Run swapped = await runBoth(t, cache);
    expect(swapped.printed, contains('return_of_invalid_type'));
    expect(swapped.timing, contains('session=swapped'));
    beforeSwapCheckForTesting = (AnalysisDriver driver) {
      beforeSwapCheckForTesting = null;
      driver.clearLibraryContext();
    };
    addTearDown(() => beforeSwapCheckForTesting = null);
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nint use() => answer() + 1;\n";
    final _Run stale = await runBoth(t, cache);
    expect(stale.printed, contains('argument_type_not_assignable'));
    expect(stale.timing, contains('reopen=stale'));
    expect(stale.timing, contains('session=new'));

    // The new session reads the bundle as it is now.
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nint use() => answer().length;\n";
    final _Run next = await runBoth(t, cache);
    expect(next.code, 0, reason: next.printed);
    expect(next.timing, contains('session=hit'));
  });

  test('kept session cold open reads each summary once and summary swap re-reads updated bytes', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final dep = Directory(p.join(tmp.path, 'swap_reads_dep'))
      ..createSync(recursive: true);
    final String depSumPath = p.join(dep.path, 'dep.sum');
    await summarizeDep(dep, 'int answer() => 42;\n');

    final _Target t = target('swap_reads_user')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..summaries.add(depSumPath);

    final spy1 = _SessionCountingProvider(PhysicalResourceProvider.INSTANCE);
    final _Run cold = await run(t, cache: cache, resourceProvider: spy1);
    expect(cold.code, 0, reason: cold.printed);
    expect(cold.timing, contains('session=new'));
    // 1 read in `_readSummaryBundles` + 1 read in `_summaryBundleUris` (down
    // from 3 before pre-reading), and 1 read for the SDK summary.
    expect(spy1.readCount(depSumPath), 2);
    expect(spy1.readCount(sdkSummary.path), 1);

    // Update dep.sum on disk: the kept session keeps using its original
    // `BoundedResourceProvider`, so swap must re-read updated bytes from
    // disk via `readSummariesWithOffsets` (not stale `preReadSummariesOf`).
    await summarizeDep(dep, 'String answer() => "ok";\n');
    final _Run swapped = await run(t, cache: cache);
    expect(swapped.code, isNot(0));
    expect(swapped.printed, contains('return_of_invalid_type'));
    expect(swapped.timing, contains('swap=changed:dep.sum'));
    expect(swapped.timing, contains('session=swapped'));
    // `_swapSummaries` read `dep.sum` once to check URIs and once in
    // `readSummariesWithOffsets` (+2 -> 4 total), plus `sdkSummary` once
    // (+1 -> 2 total).
    expect(spy1.readCount(depSumPath), 4);
    expect(spy1.readCount(sdkSummary.path), 2);
  });

  test('analyze and summarize with unusedOut read each dependency summary and SDK once per request', () async {
    final depUsed = Directory(p.join(tmp.path, 'once_unused_used_dep'))
      ..createSync(recursive: true);
    final depUnused = Directory(p.join(tmp.path, 'once_unused_idle_dep'))
      ..createSync(recursive: true);
    final String usedSum = p.join(depUsed.path, 'dep.sum');
    final String unusedSum = p.join(depUnused.path, 'dep.sum');
    await summarizeDep(depUsed, 'int answer() => 42;\n');
    await summarizeDep(
      depUnused,
      'int unusedFn() => 7;\n',
      packageName: 'unused_dep',
    );

    // 1. Sessionless `analyze` with `--unused-inputs-out`: each summary and
    // the SDK summary must be read exactly once.
    final String analyzeUnusedOut = p.join(tmp.path, 'once_analyze.unused');
    final _Target analyzeTarget = target('once_analyze_target')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..summaries.addAll([usedSum, unusedSum])
      ..unusedOut = analyzeUnusedOut;
    final spyAnalyze = _SessionCountingProvider(
      PhysicalResourceProvider.INSTANCE,
    );
    final _Run analyzeRun = await run(
      analyzeTarget,
      resourceProvider: spyAnalyze,
    );
    expect(analyzeRun.code, 0, reason: analyzeRun.printed);
    expect(spyAnalyze.readCount(usedSum), 1);
    expect(spyAnalyze.readCount(unusedSum), 1);
    expect(spyAnalyze.readCount(sdkSummary.path), 1);
    expect(File(analyzeUnusedOut).readAsStringSync().trim(), unusedSum);

    // 2. `summarize` with `--unused-inputs-out`: each summary and the SDK
    // summary must be read exactly once across open, link, and unused-inputs.
    final sumDir = Directory(p.join(tmp.path, 'once_summarize_user'))
      ..createSync(recursive: true);
    final String libDir = p.join(sumDir.path, 'lib');
    Directory(libDir).createSync(recursive: true);
    final String src = p.join(libDir, 'u.dart');
    File(src).writeAsStringSync(
      "import 'package:dep/d.dart';\nint use() => answer();\n",
    );
    final String packagesJson = p.join(sumDir.path, 'package_config.json');
    File(packagesJson).writeAsStringSync('''
{
  "configVersion": 2,
  "packages": [
    {"name": "user_pkg", "rootUri": ".", "packageUri": "lib/"},
    {"name": "dep", "rootUri": "../once_unused_used_dep", "packageUri": "lib/"}
  ]
}
''');
    final String outSum = p.join(sumDir.path, 'out.sum');
    final String sumUnusedOut = p.join(sumDir.path, 'out.unused');
    final spySum = _SessionCountingProvider(PhysicalResourceProvider.INSTANCE);
    final sumOutBuf = StringBuffer();
    final int sumCode = await runSingleRequest(
      [
        'summarize',
        '--sdk',
        _sdkDir.path,
        '--sdk-summary',
        sdkSummary.path,
        '--packages',
        packagesJson,
        '--source',
        src,
        '--uri',
        'package:user_pkg/u.dart',
        '--summary',
        usedSum,
        '--summary',
        unusedSum,
        '--unused-inputs-out',
        sumUnusedOut,
        '--out',
        outSum,
      ],
      outSink: sumOutBuf,
      errSink: sumOutBuf,
      resourceProvider: spySum,
    );
    expect(sumCode, 0, reason: '$sumOutBuf');
    expect(spySum.readCount(usedSum), 1);
    expect(spySum.readCount(unusedSum), 1);
    expect(spySum.readCount(sdkSummary.path), 1);
    expect(File(sumUnusedOut).readAsStringSync().trim(), unusedSum);
  });

  test(
    '_swapSummaries marks resalted store entries unrecorded for unused inputs',
    () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 2,
        storeMinInputs: 0,
      );
      addTearDown(cache.clear);
      final dep = Directory(p.join(tmp.path, 'swap_unused_dep'))
        ..createSync(recursive: true);
      await summarizeDep(dep, 'int answer() => 42;\n');
      final String unusedFile = p.join(tmp.path, 'swap_unused.unused');
      final _Target t = target('swap_unused')
        ..files['u.dart'] =
            "import 'package:dep/d.dart';\nint use() => answer();\n"
        ..files['v.dart'] = 'int v() => 1;\n'
        ..summaries.add(p.join(dep.path, 'dep.sum'))
        ..unusedOut = unusedFile;

      final _Run opened = await runBoth(t, cache);
      expect(opened.timing, contains('session=new'));
      expect(File(unusedFile).readAsStringSync(), isEmpty);

      await summarizeDep(dep, 'int answer() => 43;\nint extra() => 1;\n');
      final _Run swapped = await runBoth(t, cache);
      expect(swapped.timing, contains('swap=changed:dep.sum'));
      expect(swapped.timing, contains('session=swapped'));
      expect(File(unusedFile).readAsStringSync(), isEmpty);

      // Dropping below sessionMinFiles falls back to sessionless _analyze on
      // the same swapped salt; hitting store must keep unused-inputs empty.
      t.files.remove('v.dart');
      final _Run afterDrop = await run(t, cache: cache);
      expect(afterDrop.code, 0, reason: afterDrop.printed);
      expect(afterDrop.timing, isNot(contains('hits=0')));
      expect(File(unusedFile).readAsStringSync(), isEmpty);
    },
  );

  test('kept _AnalyzeSession clears _openedBundles after request', () async {
    final dep = Directory(p.join(tmp.path, 'opened_bundles_dep'))
      ..createSync(recursive: true);
    final String depSum = p.join(dep.path, 'dep.sum');
    await summarizeDep(dep, 'int answer() => 42;\n');

    // With `unusedOut` set, `keep != null` skips `_unusedAnalyzeInputs` and
    // must not leave `_openedBundles` pinned.
    final analyzeCache = AnalysisCache(
      maxBytes: 256 << 20,
      sessionMinFiles: 2,
      storeMinInputs: 0,
    );
    addTearDown(analyzeCache.clear);
    final _Target t = target('opened_bundles_analyze')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..files['v.dart'] = 'int v() => 1;\n'
      ..summaries.add(depSum)
      ..unusedOut = p.join(tmp.path, 'opened_bundles_analyze.unused');
    final _Run analyzeRun = await run(t, cache: analyzeCache);
    expect(analyzeRun.code, 0, reason: analyzeRun.printed);
    expect(analyzeRun.timing, contains('session=new'));
    expect(analyzeCache.sessions!.length, 1);
    expect(
      analyzeCache.sessions!.sessionsForTesting.any(
        sessionHasOpenedBundlesForTesting,
      ),
      isFalse,
    );
  });

  test(
    'kept _SummarySession clears _openedBundles after request',
    () async {
      final dep = Directory(p.join(tmp.path, 'opened_bundles_sum_dep'))
        ..createSync(recursive: true);
      final String depSum = p.join(dep.path, 'dep.sum');
      await summarizeDep(dep, 'int answer() => 42;\n');

      // Both with and without `--unused-inputs-out`, `_openedBundles` must be
      // cleared before the request ends.
      for (final withUnusedOut in [false, true]) {
        final sumCache = AnalysisCache(
          maxBytes: 256 << 20,
          sessionMinFiles: 1,
          storeMinInputs: 0,
        );
        addTearDown(sumCache.clear);
        final label = withUnusedOut ? 'unused' : 'nounused';
        final String dir = p.join(tmp.path, 'opened_bundles_sum_$label');
        final String stage = p.join(dir, 'stage');
        final String src = p.join(dir, 'in', 'lib', 'u.dart');
        File(src)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            "import 'package:dep/d.dart';\nint use() => answer();\n",
          );
        final args = <String>[
          'summarize',
          '--sdk',
          _sdkDir.path,
          '--stage-dir',
          stage,
          '--summary-root',
          stage,
          '--packages',
          p.join(stage, 'u.package_config.json'),
          '--out',
          p.join(dir, 'u.sum'),
          if (withUnusedOut) ...[
            '--unused-inputs-out',
            p.join(dir, 'u.unused'),
          ],
          '--sdk-summary',
          sdkSummary.path,
          '--source',
          p.join(stage, 'lib', 'u.dart'),
          '--stage-from',
          src,
          '--uri',
          'package:user_$label/u.dart',
          '--package-record',
          'user_$label\t\t3.0',
          '--own-root',
          'user_$label\t$stage',
          '--summary',
          depSum,
          '--package-record',
          'dep\tlib\t3.0',
        ];
        final digests = <String, Uint8List>{
          for (final String path in [sdkSummary.path, depSum, src])
            p.normalize(path): Uint8List.fromList(
              sha256.convert(File(path).readAsBytesSync()).bytes,
            ),
        };
        final printed = StringBuffer();
        final timing = WorkerTiming('t');
        final int code = await runCachedRequest(
          args,
          outSink: printed,
          errSink: printed,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
          analysisCache: sumCache,
          inputDigests: digests,
          timing: timing,
        );
        expect(code, 0, reason: '$printed');
        expect(timing.line(), contains('session=new'), reason: timing.line());
        expect(sumCache.sessions!.length, 1);
        expect(
          sumCache.sessions!.sessionsForTesting.any(
            sessionHasOpenedBundlesForTesting,
          ),
          isFalse,
          reason: 'withUnusedOut=$withUnusedOut',
        );
      }
    },
    skip: Platform.isWindows
        ? 'summary sessions are disabled on Windows'
        : false,
  );

  test('a request without input digests uses no session', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final _Target t = target('nodigests')..files.addAll(chain('n', 3));
    final out = StringBuffer();
    final timing = WorkerTiming('t');
    final int code = await runCachedRequest(
      t.write().args,
      outSink: out,
      errSink: out,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
      analysisCache: cache,
      timing: timing,
    );
    expect(code, 0, reason: '$out');
    expect(timing.line(), isNot(contains('session=')));
    expect(cache.sessions!.length, 0);
  });

  group('AnalysisSessions', () {
    test(
      'closes the least recently used sessions over its file bound',
      () async {
        final sessions = AnalysisSessions(maxFiles: 10, overheadFiles: 0);
        final a = _Fake(4);
        final b = _Fake(4);
        final c = _Fake(4);
        await sessions.put('a', a);
        await sessions.put('b', b);
        expect(sessions.take('a'), same(a));
        await sessions.put('a', a);
        await sessions.put('c', c);
        expect(b.disposed, isTrue);
        expect(a.disposed, isFalse);
        expect(sessions.length, 2);
        await sessions.put('big', _Fake(11));
        expect(sessions.length, 0);
        await sessions.close();
      },
    );

    test('counts what each session costs beyond its files', () async {
      final sessions = AnalysisSessions(maxFiles: 10, overheadFiles: 3);
      final a = _Fake(2);
      await sessions.put('a', a);
      await sessions.put('b', _Fake(2));
      // 2 + 3 for each: a third does not fit with both.
      await sessions.put('c', _Fake(2));
      expect(a.disposed, isTrue);
      expect(sessions.length, 2);
      await sessions.close();
    });

    test('a package under the bound keeps none', () async {
      final cache = AnalysisCache(maxBytes: 256 << 20, storeMinInputs: 0);
      addTearDown(cache.clear);
      final _Target t = target('small')..files.addAll(chain('s', 3));
      final _Run first = await runBoth(t, cache);
      expect(first.timing, isNot(contains('session=')));
      expect(cache.sessions!.length, 0);
    });

    test(
      'session bar counts own staged Dart files rather than input digests',
      () async {
        final Directory sessionTmp = tmp.createTempSync('session_bar_tmp');
        final cache = AnalysisCache(
          maxBytes: 256 << 20,
          sessionMinFiles: 10,
          storeMinInputs: 0,
          sessionTempDir: sessionTmp.path,
        );
        addTearDown(cache.clear);
        final String analyzeRoot = p.join(
          sessionTmp.path,
          'rules_dart_analyze',
        );

        // 2 own Dart files + 100 summary digests (> 100 total input digests):
        // must NOT open or keep a session when minFiles is 10.
        final _Target small = target('small_many_digests')
          ..files.addAll(chain('s', 2));
        for (var i = 0; i < 100; i++) {
          final digestFile = File(p.join(small.dir, 'in', 'dep_$i.digest'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('package:dep_$i/d.dart\t0123456789abcdef\n');
          small.digests.add(digestFile.path);
        }
        final _Run smallRun = await runBoth(small, cache);
        expect(smallRun.code, 0, reason: smallRun.printed);
        expect(smallRun.timing, isNot(contains('session=')));
        expect(cache.sessions!.length, 0);
        expect(cache.sessions!.dirsForTesting, isEmpty);
        if (Directory(analyzeRoot).existsSync()) {
          expect(
            Directory(analyzeRoot).listSync().where(
              (e) => RegExp(r'^[0-9a-f]{16}\.').hasMatch(p.basename(e.path)),
            ),
            isEmpty,
          );
        }

        // 10 own Dart files (>= 10): DOES open and keep a session, and a
        // body edit hits it.
        final _Target large = target('ten_own_files')
          ..files.addAll(chain('k', 10));
        final _Run first = await runBoth(large, cache);
        expect(first.code, 0, reason: first.printed);
        expect(first.timing, contains('session=new'));
        expect(cache.sessions!.length, 1);

        large.files['f9.dart'] = large.files['f9.dart']!.replaceFirst(
          '1;',
          '2;',
        );
        final _Run second = await runBoth(large, cache);
        expect(second.code, 0, reason: second.printed);
        expect(second.timing, contains('session=hit'));
      },
    );

    test('takes its flag', () {
      final args = ['--analysis-session-files=0', '--other'];
      expect(takeAnalysisCacheFlags(args)!.sessions, isNull);
      expect(args, ['--other']);
      expect(takeAnalysisCacheFlags([])!.sessions!.maxFiles, 30000);
      expect(takeAnalysisCacheFlags([])!.sessions!.minFiles, 1024);
      expect(
        takeAnalysisCacheFlags([])!.storeMinInputs,
        defaultAnalysisStoreMinInputs,
      );
      expect(
        takeAnalysisCacheFlags(['--analysis-store-min-inputs=0'])!
            .storeMinInputs,
        0,
      );
      expect(takeAnalysisCacheFlags([])!.fineDependencies, isFalse);
      expect(
        takeAnalysisCacheFlags(['--analysis-fine-dependencies'])!
            .fineDependencies,
        isTrue,
      );
      // Fine-grained dependencies keep the disk tier too.
      final String dir = Directory.systemTemp.createTempSync('fine').path;
      addTearDown(() => Directory(dir).deleteSync(recursive: true));
      expect(
        takeAnalysisCacheFlags(['--analysis-cache-dir=$dir'])!.store.disk,
        isNotNull,
      );
      expect(
        takeAnalysisCacheFlags([
          '--analysis-cache-dir=$dir',
          '--analysis-fine-dependencies',
        ])!.store.disk,
        isNotNull,
      );
      expect(
        takeAnalysisCacheFlags(['--analysis-session-min-files=5'])!
            .sessions!
            .minFiles,
        5,
      );
      expect(
        () => takeAnalysisCacheFlags(['--analysis-session-files=x']),
        throwsFormatException,
      );
    });

    test('eviction, self-eviction, and close delete slot folders and release lock FDs', () async {
      final Directory sessionTmp = tmp.createTempSync('sessions_evict');
      final sessions = AnalysisSessions(
        maxFiles: 10,
        overheadFiles: 0,
        tempDir: sessionTmp.path,
      );
      addTearDown(sessions.close);
      final String analyzeRoot = p.join(sessionTmp.path, 'rules_dart_analyze');
      final String holder = _writeLockHolder(tmp);

      final String dirA = sessions.projectDir('proj_a');
      final String slotA = p.dirname(dirA);
      final String lockA = p.join(slotA, '.lock');
      expect(Directory(slotA).existsSync(), isTrue);
      expect(File(lockA).existsSync(), isTrue);
      expect(await _tryLockInChild(holder, lockA), isFalse);

      final a = _Fake(6);
      await sessions.put('proj_a', a);
      final String dirB = sessions.projectDir('proj_b');
      final String slotB = p.dirname(dirB);
      final b = _Fake(6);
      await sessions.put('proj_b', b);

      // 'proj_a' was evicted: its folder, _dirs entry, and lock FD are gone.
      expect(a.disposed, isTrue);
      expect(sessions.dirsForTesting.containsKey('proj_a'), isFalse);
      expect(Directory(slotA).existsSync(), isFalse);
      expect(
        _openLockFds(analyzeRoot).any((t) => t.startsWith(slotA)),
        isFalse,
      );
      expect(await _tryLockInChild(holder, lockA), isTrue);

      // Self-eviction (> maxFiles on its own) cleans up immediately too.
      final String dirBig = sessions.projectDir('proj_big');
      final String slotBig = p.dirname(dirBig);
      final big = _Fake(11);
      await sessions.put('proj_big', big);
      expect(big.disposed, isTrue);
      expect(sessions.dirsForTesting.containsKey('proj_big'), isFalse);
      expect(Directory(slotBig).existsSync(), isFalse);
      expect(await _tryLockInChild(holder, p.join(slotBig, '.lock')), isTrue);

      // Closing removes the remaining session's folder and lock FD.
      await sessions.close();
      expect(b.disposed, isTrue);
      expect(sessions.dirsForTesting, isEmpty);
      expect(Directory(slotB).existsSync(), isFalse);
      expect(_openLockFds(analyzeRoot), isEmpty);
      expect(await _tryLockInChild(holder, p.join(slotB, '.lock')), isTrue);
    });

    test('warm reopen keeps path stability while failure releases slot folders and locks', () async {
      final Directory sessionTmp = tmp.createTempSync('sessions_reopen');
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        sessionTempDir: sessionTmp.path,
      );
      addTearDown(cache.clear);
      final String analyzeRoot = p.join(sessionTmp.path, 'rules_dart_analyze');
      final _Target t = target('stable')..files.addAll(chain('s', 4));
      expect((await runBoth(t, cache)).code, 0);
      expect(cache.sessions!.length, 1);
      final String firstSlot = p.dirname(
        cache.sessions!.dirsForTesting.values.single,
      );
      expect(
        p.basename(firstSlot),
        matches(RegExp(r'^[0-9a-f]{16}\.0(?:\.\d+)?$')),
      );

      // Reopening keeps the exact same slot directory path.
      t.options = 'linter:\n  rules: []\n';
      final _Run reopened = await runBoth(t, cache);
      expect(reopened.timing, contains('session=new'));
      expect(
        p.dirname(cache.sessions!.dirsForTesting.values.single),
        firstSlot,
      );

      // Failing a session (missing baseline) leaves zero sessions, zero slot dirs, zero lock FDs.
      final ({List<String> args, Map<String, Uint8List> digests}) badReq = t
          .write();
      final outErr = StringBuffer();
      final int failCode = await runCachedRequest(
        [
          ...badReq.args,
          '--baseline',
          p.join(tmp.path, 'missing_baseline.json'),
        ],
        outSink: outErr,
        errSink: outErr,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
        analysisCache: cache,
        inputDigests: badReq.digests,
      );
      expect(failCode, isNot(0));
      expect(cache.sessions!.length, 0);
      expect(cache.sessions!.dirsForTesting, isEmpty);
      expect(Directory(firstSlot).existsSync(), isFalse);
      expect(_openLockFds(analyzeRoot), isEmpty);
    });

    test('persistent worker stdin EOF disposes sessions and cleans up temp folders', () async {
      final Directory sessionTmp = tmp.createTempSync('worker_eof_tmp');
      final String analyzeRoot = p.join(sessionTmp.path, 'rules_dart_analyze');
      final _Target t = target('eof_worker')..files.addAll(chain('w', 4));
      final ({List<String> args, Map<String, Uint8List> digests}) req = t
          .write();

      final input = StreamController<List<int>>();
      final outputBytes = StreamController<List<int>>();
      addTearDown(() async {
        await input.close();
        await outputBytes.close();
      });
      final Future<Uint8List> firstResponse = WorkerFrames(outputBytes.stream)
          .first;
      final outSink = IOSink(outputBytes.sink);
      final Future<void> workerDone = runPersistentWorker(
        [
          '--persistent_worker',
          '--analysis-session-min-files=1',
          '--analysis-store-min-inputs=0',
        ],
        input: input.stream,
        output: outSink,
        sessionTempDir: sessionTmp.path,
      );

      input.add(_encodeWorkRequest(1, req.args, req.digests));
      await firstResponse.timeout(const Duration(seconds: 60));

      // While the worker is alive, the session slot directory exists.
      expect(Directory(analyzeRoot).listSync(), isNotEmpty);

      // Closing stdin (EOF) triggers worker shutdown cleanup.
      await input.close();
      await workerDone.timeout(const Duration(seconds: 30));
      await outSink.close();

      expect(Directory(analyzeRoot).listSync(), isEmpty);
      expect(_openLockFds(analyzeRoot), isEmpty);
    });

    test('sessionless analyze uses short worker dir outside deep --project and cleans up on shutdown', () async {
      final Directory sessionTmp = tmp.createTempSync('worker_short_tmp');
      final String analyzeRoot = p.join(sessionTmp.path, 'rules_dart_analyze');
      final String deepStage = p.join(
        tmp.path,
        'very',
        'deep',
        'nested',
        'stage',
        'dir',
      );
      final String deepProject = p.join(deepStage, 'deep_app.proj');
      final _Target t = target('short_worker')
        ..files['f0.dart'] =
            "import 'file:///etc/hosts';\nvoid main() { print(1); }\n";
      final ({List<String> args, Map<String, Uint8List> digests}) req = t
          .write();
      final List<String> args = [...req.args];
      args[args.indexOf('--project') + 1] = deepProject;

      final input = StreamController<List<int>>();
      final outputBytes = StreamController<List<int>>();
      addTearDown(() async {
        await input.close();
        await outputBytes.close();
      });
      final Future<Uint8List> firstResponse = WorkerFrames(outputBytes.stream)
          .first;
      final outSink = IOSink(outputBytes.sink);
      final Future<void> workerDone = runPersistentWorker(
        ['--persistent_worker', '--analysis-session-min-files=10'],
        input: input.stream,
        output: outSink,
        sessionTempDir: sessionTmp.path,
      );

      input.add(_encodeWorkRequest(1, args, req.digests));
      final ({int exitCode, String output}) res = _decodeWorkResponse(
        await firstResponse.timeout(const Duration(seconds: 60)),
      );
      expect(res.exitCode, isNot(0));
      // Printed guard path names the request's deep --project, not temp dir.
      expect(
        res.output.replaceAll(r'\', '/'),
        contains(deepProject.replaceAll(r'\', '/')),
      );
      expect(
        res.output.replaceAll(r'\', '/'),
        isNot(contains(analyzeRoot.replaceAll(r'\', '/'))),
      );
      // Deep --project directory was never created; worker scratch dir exists
      // with only its .lock (project layout was removed after the request).
      expect(Directory(deepStage).existsSync(), isFalse);
      expect(Directory(analyzeRoot).existsSync(), isTrue);
      final List<FileSystemEntity> slots = Directory(analyzeRoot).listSync();
      expect(slots, hasLength(1));
      expect(
        Directory(slots.single.path)
            .listSync()
            .map((e) => p.basename(e.path))
            .toList(),
        ['.lock'],
      );

      // Worker shutdown removes the scratch folder and releases the lock FD.
      await input.close();
      await workerDone.timeout(const Duration(seconds: 30));
      await outSink.close();
      expect(Directory(analyzeRoot).listSync(), isEmpty);
      expect(_openLockFds(analyzeRoot), isEmpty);

      // With --analysis-cache-mb=0 (sessions and byte store off), the worker
      // still uses and cleans up its short directory on shutdown.
      final inputNoCache = StreamController<List<int>>();
      final outputNoCache = StreamController<List<int>>();
      addTearDown(() async {
        await inputNoCache.close();
        await outputNoCache.close();
      });
      final Future<Uint8List> noCacheResp = WorkerFrames(outputNoCache.stream)
          .first;
      final outSinkNoCache = IOSink(outputNoCache.sink);
      final Future<void> noCacheDone = runPersistentWorker(
        ['--persistent_worker', '--analysis-cache-mb=0'],
        input: inputNoCache.stream,
        output: outSinkNoCache,
        sessionTempDir: sessionTmp.path,
      );
      inputNoCache.add(_encodeWorkRequest(2, args, req.digests));
      final ({int exitCode, String output}) resNoCache = _decodeWorkResponse(
        await noCacheResp.timeout(const Duration(seconds: 60)),
      );
      expect(resNoCache.exitCode, isNot(0));
      expect(
        resNoCache.output.replaceAll(r'\', '/'),
        contains(deepProject.replaceAll(r'\', '/')),
      );
      expect(Directory(deepStage).existsSync(), isFalse);
      expect(Directory(analyzeRoot).listSync(), hasLength(1));
      await inputNoCache.close();
      await noCacheDone.timeout(const Duration(seconds: 30));
      await outSinkNoCache.close();
      expect(Directory(analyzeRoot).listSync(), isEmpty);
      expect(_openLockFds(analyzeRoot), isEmpty);
    });

    test('store-gated small analyze keeps short worker dir while skipping the store', () async {
      final Directory sessionTmp = tmp.createTempSync('gate_short_tmp');
      final String analyzeRoot = p.join(sessionTmp.path, 'rules_dart_analyze');
      final String cacheDir = p.join(tmp.path, 'gate_short_disk');
      final String deepStage = p.join(
        tmp.path,
        'gate',
        'deep',
        'nested',
        'stage',
      );
      final String deepProject = p.join(deepStage, 'gated_app.proj');
      final _Target t = target('gate_short_worker')
        ..files['f0.dart'] =
            "import 'file:///etc/hosts';\nvoid main() { print(1); }\n";
      final ({List<String> args, Map<String, Uint8List> digests}) req = t
          .write();
      final List<String> args = [...req.args];
      args[args.indexOf('--project') + 1] = deepProject;
      final Map<String, Uint8List> manySumDigests = {
        ...req.digests,
        for (var i = 0; i < 25; i++)
          p.normalize(p.join(tmp.path, 'gate_worker_dep_$i.sum')): Uint8List(
            32,
          ),
      };

      final input = StreamController<List<int>>();
      final outputBytes = StreamController<List<int>>();
      addTearDown(() async {
        await input.close();
        await outputBytes.close();
      });
      final Future<Uint8List> firstResponse = WorkerFrames(outputBytes.stream)
          .first;
      final outSink = IOSink(outputBytes.sink);
      final Future<void> workerDone = runPersistentWorker(
        ['--persistent_worker', '--analysis-cache-dir=$cacheDir'],
        input: input.stream,
        output: outSink,
        sessionTempDir: sessionTmp.path,
      );

      input.add(_encodeWorkRequest(1, args, manySumDigests));
      final ({int exitCode, String output}) res = _decodeWorkResponse(
        await firstResponse.timeout(const Duration(seconds: 60)),
      );
      expect(res.exitCode, isNot(0));
      expect(
        res.output.replaceAll(r'\', '/'),
        contains(deepProject.replaceAll(r'\', '/')),
      );
      expect(
        res.output.replaceAll(r'\', '/'),
        isNot(contains(analyzeRoot.replaceAll(r'\', '/'))),
      );
      expect(Directory(deepStage).existsSync(), isFalse);
      final List<FileSystemEntity> slots = Directory(analyzeRoot).listSync();
      expect(slots, hasLength(1));
      expect(p.basename(slots.single.path), startsWith('s.'));
      expect(
        Directory(slots.single.path)
            .listSync()
            .map((e) => p.basename(e.path))
            .toList(),
        ['.lock'],
      );

      await input.close();
      await workerDone.timeout(const Duration(seconds: 30));
      await outSink.close();
      expect(Directory(analyzeRoot).listSync(), isEmpty);
      expect(_openLockFds(analyzeRoot), isEmpty);
      // Store was bypassed despite 25 .sum inputs, so nothing was persisted.
      expect(Directory(cacheDir).listSync(), isEmpty);

      // Direct runSingleRequest with analysisCache (and no explicit shortDir)
      // must still use analysisCache.shortDir even when gated out of store.
      final directCache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionTempDir: sessionTmp.path,
      );
      addTearDown(directCache.clear);
      final directOut = StringBuffer();
      final directErr = StringBuffer();
      final int directCode = await runSingleRequest(
        args,
        outSink: directOut,
        errSink: directErr,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
        analysisCache: directCache,
        inputDigests: manySumDigests,
      );
      expect(directCode, isNot(0));
      expect(Directory(deepStage).existsSync(), isFalse);
      expect(
        '$directOut$directErr'.replaceAll(r'\', '/'),
        contains(deepProject.replaceAll(r'\', '/')),
      );
      expect(directCache.store.length, 0);
      expect(Directory(analyzeRoot).listSync(), hasLength(1));
      expect(
        p.basename(Directory(analyzeRoot).listSync().single.path),
        startsWith('s.'),
      );
      await directCache.clear();
      expect(Directory(analyzeRoot).listSync(), isEmpty);

      // With --analysis-store-min-inputs=0 and --verify-analysis-cache, a
      // clean 1-file request uses both the store and short dir cleanly.
      final String cacheDirZero = p.join(tmp.path, 'gate_zero_disk');
      final _Target cleanTarget = target('gate_zero_worker')
        ..files['f0.dart'] = 'int mainValue() => 1;\n';
      final ({List<String> args, Map<String, Uint8List> digests}) cleanReq =
          cleanTarget.write();
      final List<String> cleanArgs = [...cleanReq.args];
      cleanArgs[cleanArgs.indexOf('--project') + 1] = deepProject;
      final inputZero = StreamController<List<int>>();
      final outputZero = StreamController<List<int>>();
      addTearDown(() async {
        await inputZero.close();
        await outputZero.close();
      });
      final Future<Uint8List> zeroResp = WorkerFrames(outputZero.stream).first;
      final outSinkZero = IOSink(outputZero.sink);
      final Future<void> zeroDone = runPersistentWorker(
        [
          '--persistent_worker',
          '--analysis-store-min-inputs=0',
          '--analysis-cache-dir=$cacheDirZero',
          '--verify-analysis-cache',
        ],
        input: inputZero.stream,
        output: outSinkZero,
        sessionTempDir: sessionTmp.path,
      );
      inputZero.add(_encodeWorkRequest(2, cleanArgs, cleanReq.digests));
      final ({int exitCode, String output}) zeroRes = _decodeWorkResponse(
        await zeroResp.timeout(const Duration(seconds: 60)),
      );
      expect(zeroRes.exitCode, 0, reason: zeroRes.output);
      expect(Directory(deepStage).existsSync(), isFalse);
      expect(Directory(analyzeRoot).listSync(), hasLength(1));
      await inputZero.close();
      await zeroDone.timeout(const Duration(seconds: 30));
      await outSinkZero.close();
      expect(Directory(analyzeRoot).listSync(), isEmpty);
      expect(Directory(cacheDirZero).listSync(), isNotEmpty);
    });

    test('short worker dir startup cleans stale unlocked s.* folders but keeps live locked ones', () async {
      final Directory sharedTmp = tmp.createTempSync('short_stale');
      final String analyzeRoot = p.join(sharedTmp.path, 'rules_dart_analyze');
      Directory(analyzeRoot).createSync(recursive: true);
      final String holder = _writeLockHolder(tmp);

      final String liveSlot = p.join(analyzeRoot, 's.0');
      final String deadSlot = p.join(analyzeRoot, 's.1');
      Directory(liveSlot).createSync(recursive: true);
      Directory(deadSlot).createSync(recursive: true);
      final DateTime oldTime = DateTime.now().subtract(
        const Duration(hours: 1),
      );
      final lockLive = File(p.join(liveSlot, '.lock'))
        ..createSync()
        ..setLastModifiedSync(oldTime);
      File(p.join(deadSlot, '.lock'))
        ..createSync()
        ..setLastModifiedSync(oldTime);

      final Process liveWorker = await _startLockHolder(holder, lockLive.path);
      addTearDown(() => _stopLockHolder(liveWorker));

      final shortDir = AnalyzeShortDir(tempDir: sharedTmp.path);
      addTearDown(shortDir.close);
      final String acquired = shortDir.dir();
      expect(p.basename(acquired), isNot('s.0'));
      expect(Directory(liveSlot).existsSync(), isTrue);
      expect(Directory(deadSlot).existsSync(), isFalse);

      await shortDir.close();
      await _stopLockHolder(liveWorker);
    });

    test('two live workers: startup cleans dead stale folders but never live locked or fresh folders', () async {
      final Directory sharedTmp = tmp.createTempSync('two_workers');
      final String analyzeRoot = p.join(sharedTmp.path, 'rules_dart_analyze');
      Directory(analyzeRoot).createSync(recursive: true);
      final String holder = _writeLockHolder(tmp);

      String hashOf(String project) => sha256
          .convert(utf8.encode('${Directory.current.path}\u0000$project'))
          .toString()
          .substring(0, 16);

      final String proj1 = p.join(tmp.path, 'w1_proj');
      final String proj2 = p.join(tmp.path, 'w2_proj');
      final String proj3 = p.join(tmp.path, 'w3_proj');
      final String slot1 = p.join(analyzeRoot, '${hashOf(proj1)}.0');
      final String slot2 = p.join(analyzeRoot, '${hashOf(proj2)}.0');
      final String slot3 = p.join(analyzeRoot, '${hashOf(proj3)}.0');
      Directory(slot1).createSync(recursive: true);
      Directory(slot2).createSync(recursive: true);
      Directory(slot3).createSync(recursive: true);
      final DateTime oldTime = DateTime.now().subtract(
        const Duration(hours: 1),
      );
      final lock1 = File(p.join(slot1, '.lock'))
        ..createSync()
        ..setLastModifiedSync(oldTime);
      final lock2 = File(p.join(slot2, '.lock'))
        ..createSync()
        ..setLastModifiedSync(oldTime);
      // Fresh unlocked folder (must not be deleted by startup scan).
      File(p.join(slot3, '.lock')).createSync();

      // Spawn two real helper worker processes locking slot1 and slot2.
      final Process worker1 = await _startLockHolder(holder, lock1.path);
      addTearDown(() => _stopLockHolder(worker1));
      final Process worker2 = await _startLockHolder(holder, lock2.path);
      addTearDown(() => _stopLockHolder(worker2));

      // Stop worker2 to simulate a crashed worker leaving stale slot2 behind:
      // it exits without unlocking or deleting anything.
      await _stopLockHolder(worker2);

      // A starting worker opens its first directory in the shared temp root.
      final starter = AnalysisSessions(maxFiles: 100, tempDir: sharedTmp.path);
      addTearDown(starter.close);

      // Requesting proj1 must NOT touch worker1's locked aged slot1.
      final String starterDir = starter.projectDir(proj1);
      final String starterSlot = p.dirname(starterDir);
      expect(Directory(slot1).existsSync(), isTrue);
      expect(starterSlot, isNot(slot1));
      // Worker2's dead + aged slot2 WAS deleted.
      expect(Directory(slot2).existsSync(), isFalse);
      // Fresh unlocked slot3 was NOT deleted.
      expect(Directory(slot3).existsSync(), isTrue);

      // Parameterized staleAge=0 cleans unlocked slot3 while keeping live locked slot1 and starterSlot.
      final starterZero = AnalysisSessions(
        maxFiles: 100,
        tempDir: sharedTmp.path,
        staleAge: Duration.zero,
      );
      addTearDown(starterZero.close);
      starterZero.projectDir(p.join(tmp.path, 'w4_proj'));
      expect(Directory(slot1).existsSync(), isTrue);
      expect(Directory(starterSlot).existsSync(), isTrue);
      expect(Directory(slot3).existsSync(), isFalse);

      await starterZero.close();
      await starter.close();
      await _stopLockHolder(worker1);
    });

    test('BundleManifests attaches dart:* handles without retaining duplicate SDK bytes', () async {
      final String depDir = p.join(tmp.path, 'sdk_dedup_dep');
      final String sumPath = p.join(depDir, 'dep.sum');
      await summarizeLibraries(Directory(depDir), {
        'lib.dart': 'int value() => 1;\n',
      });
      final _Target userTarget = target('sdk_dedup_user')
        ..files['u.dart'] =
            "import 'package:dep/lib.dart';\nint f() => value();\n"
        ..summaries.add(sumPath);
      final cache = AnalysisCache(
        maxBytes: 64 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: true,
      );
      addTearDown(cache.clear);
      BundleManifests? captured;
      beforeSwapCheckForTesting = (AnalysisDriver driver) {
        captured = bundleManifestsOf[driver];
      };
      addTearDown(() => beforeSwapCheckForTesting = null);
      await runBoth(userTarget, cache);
      userTarget.files['u.dart'] =
          "import 'package:dep/lib.dart';\nint f() => value() + 1;\n";
      await runBoth(userTarget, cache);
      expect(captured, isNotNull);
      expect(captured!.handles.keys.any((Uri u) => u.isScheme('dart')), isTrue);
      expect(
        captured!.bytesForTesting.keys.any((Uri u) => u.isScheme('dart')),
        isFalse,
      );
    });

    test('runPersistentWorker evicts over --analysis-max-rss-mb and cancels idle timer on exit', () async {
      final Directory sessionTmp = tmp.createTempSync('rss_worker');
      final String analyzeRoot = p.join(sessionTmp.path, 'rules_dart_analyze');
      final _Target cleanTarget = target('rss_target')
        ..files['f0.dart'] = 'int ok() => 1;\n';
      final ({List<String> args, Map<String, Uint8List> digests}) req =
          cleanTarget.write();
      final input = StreamController<List<int>>();
      final output = StreamController<List<int>>();
      final queue = <Uint8List>[];
      Completer<Uint8List>? waiter;
      final StreamSubscription<Uint8List> sub = WorkerFrames(output.stream)
          .listen((Uint8List frame) {
            final pending = waiter;
            if (pending != null && !pending.isCompleted) {
              waiter = null;
              pending.complete(frame);
            } else {
              queue.add(frame);
            }
          });
      Future<Uint8List> nextResponse() {
        if (queue.isNotEmpty) {
          return Future<Uint8List>.value(queue.removeAt(0));
        }
        final c = Completer<Uint8List>();
        waiter = c;
        return c.future;
      }

      final outSink = IOSink(output.sink);
      addTearDown(() async {
        await input.close();
        await sub.cancel();
        await outSink.close();
        await output.close();
      });
      int simRssBytes = 50 << 20;
      final Future<void> done = runPersistentWorker(
        [
          '--persistent_worker',
          '--analysis-store-min-inputs=0',
          '--analysis-session-min-files=1',
          '--analysis-max-rss-mb=100',
        ],
        input: input.stream,
        output: outSink,
        sessionTempDir: sessionTmp.path,
        currentRssBytes: () => simRssBytes,
        idleTrimDelay: const Duration(milliseconds: 30),
      );

      // 1st request below RSS budget opens a session cleanly.
      input.add(_encodeWorkRequest(1, req.args, req.digests));
      expect(
        _decodeWorkResponse(
          await nextResponse().timeout(const Duration(seconds: 60)),
        ).exitCode,
        0,
      );
      expect(Directory(analyzeRoot).listSync(), hasLength(1));

      // Let idle timer fire cleanly between requests.
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // 2nd request exceeds simulated RSS (150 MB > 100 MB), triggering eviction.
      simRssBytes = 150 << 20;
      input.add(_encodeWorkRequest(2, req.args, req.digests));
      expect(
        _decodeWorkResponse(
          await nextResponse().timeout(const Duration(seconds: 60)),
        ).exitCode,
        0,
      );
      expect(Directory(analyzeRoot).listSync(), isEmpty);

      await input.close();
      await done.timeout(const Duration(seconds: 30));
      await sub.cancel();
      await outSink.close();
      expect(Directory(analyzeRoot).listSync(), isEmpty);
    });

    test('runSingleRequest strips --analysis-max-rss-mb and rejects invalid values', () async {
      final _Target cleanTarget = target('single_req_rss')
        ..files['f0.dart'] = 'int ok() => 1;\n';
      final ({List<String> args, Map<String, Uint8List> digests}) req =
          cleanTarget.write();
      final outSink = StringBuffer();
      final errSink = StringBuffer();
      final int okCode = await runSingleRequest(
        ['--analysis-max-rss-mb=1536', ...req.args],
        outSink: outSink,
        errSink: errSink,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
      );
      expect(okCode, 0, reason: '$outSink$errSink');

      errSink.clear();
      final int badCode = await runSingleRequest(
        ['--analysis-max-rss-mb=bad', 'analyze'],
        outSink: outSink,
        errSink: errSink,
        resourceProvider: PhysicalResourceProvider.INSTANCE,
      );
      expect(badCode, 64);
      expect(errSink.toString(), contains('--analysis-max-rss-mb=bad'));
    });

    test('runPersistentWorker reads RULES_DART_ANALYSIS_MAX_RSS_MB and allows CLI override', () async {
      final _Target cleanTarget = target('rss_env_target')
        ..files['f0.dart'] = 'int ok() => 1;\n';
      final ({List<String> args, Map<String, Uint8List> digests}) req =
          cleanTarget.write();

      Future<int> runWithArgs(List<String> startupArgs) async {
        final Directory sessionTmp = tmp.createTempSync('rss_env_worker');
        final String analyzeRoot = p.join(
          sessionTmp.path,
          'rules_dart_analyze',
        );
        final input = StreamController<List<int>>();
        final output = StreamController<List<int>>();
        final queue = <Uint8List>[];
        Completer<Uint8List>? waiter;
        final StreamSubscription<Uint8List> sub = WorkerFrames(output.stream)
            .listen((Uint8List frame) {
              final pending = waiter;
              if (pending != null && !pending.isCompleted) {
                waiter = null;
                pending.complete(frame);
              } else {
                queue.add(frame);
              }
            });
        Future<Uint8List> nextResponse() {
          if (queue.isNotEmpty) {
            return Future<Uint8List>.value(queue.removeAt(0));
          }
          final c = Completer<Uint8List>();
          waiter = c;
          return c.future;
        }

        final outSink = IOSink(output.sink);
        addTearDown(() async {
          await input.close();
          await sub.cancel();
          await outSink.close();
          await output.close();
        });
        final Future<void> done = runPersistentWorker(
          startupArgs,
          input: input.stream,
          output: outSink,
          sessionTempDir: sessionTmp.path,
          currentRssBytes: () => 150 << 20,
          idleTrimDelay: Duration.zero,
          environment: const {'RULES_DART_ANALYSIS_MAX_RSS_MB': '100'},
        );
        input.add(_encodeWorkRequest(1, req.args, req.digests));
        expect(
          _decodeWorkResponse(
            await nextResponse().timeout(const Duration(seconds: 60)),
          ).exitCode,
          0,
        );
        final int remainingSlots = Directory(analyzeRoot).listSync().length;
        await input.close();
        await done.timeout(const Duration(seconds: 30));
        await sub.cancel();
        await outSink.close();
        return remainingSlots;
      }

      // Env 100 MB triggers eviction of the 150 MB worker session immediately.
      expect(
        await runWithArgs([
          '--persistent_worker',
          '--analysis-store-min-inputs=0',
          '--analysis-session-min-files=1',
        ]),
        0,
      );
      // CLI flag 200 MB overrides env 100 MB, keeping the 150 MB session open.
      expect(
        await runWithArgs([
          '--persistent_worker',
          '--analysis-store-min-inputs=0',
          '--analysis-session-min-files=1',
          '--analysis-max-rss-mb=200',
        ]),
        1,
      );
    });
  });
}

/// A target's inputs and the `analyze` request over them.
final class _Target {
  _Target(this.name, this.dir, this.sdkSummary);

  final String name;
  final String dir;
  final String sdkSummary;
  final Map<String, String> files = {};
  String options = 'linter:\n  rules:\n    - avoid_print\n';
  final List<String> summaries = [];
  final List<String> digests = [];
  final List<String> extraPackages = [];
  bool named = false;
  String? unusedOut;

  String get project => p.join(dir, 'out', '$name.stage', '$name.proj');
  String get stamp => p.join(dir, 'out', '$name.analyzed');
  String input(String rel) => p.join(dir, 'in', rel);

  /// Writes the inputs and the manifest, and returns the arguments and
  /// the digest of every input.
  ({List<String> args, Map<String, Uint8List> digests}) write() {
    final String opts = input('analysis_options.yaml');
    final inputs = <String>[opts, sdkSummary, ...summaries, ...digests];
    File(opts)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(options);
    final records = <String>[
      'name\t$name',
      'sdk\t${Platform.version.split(' ').first}',
      'named\t${named ? '1' : '0'}',
      'pkg\t$name\tpkg/$name\t3.0\t',
      ...extraPackages,
    ];
    for (final MapEntry(key: String rel, value: String text) in files.entries) {
      final String path = input('pkg/$name/lib/$rel');
      File(path)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
      inputs.add(path);
      records.add('file\t$path\tpkg/$name/lib/$rel\t\t0');
    }
    records.add('file\t$opts\tanalysis_options.yaml\t\t0');
    for (final String rel in files.keys) {
      records.add('own\t${input('pkg/$name/lib/$rel')}\tpkg/$name/lib/$rel');
    }
    records.add('options\t$opts\tanalysis_options.yaml');
    final String manifest = p.join(dir, 'out', '$name.layout');
    File(manifest)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('${records.join('\n')}\n');
    inputs.add(manifest);
    return (
      args: [
        'analyze',
        '--sdk',
        _sdkDir.path,
        '--layout',
        manifest,
        '--project',
        project,
        '--stamp',
        stamp,
        '--sdk-summary',
        sdkSummary,
        for (final String rel in files.keys) ...[
          '--source',
          'src/pkg/$name/lib/$rel',
        ],
        for (final String s in summaries) ...['--summary', s],
        for (final String d in digests) ...['--summary-digest', d],
        if (unusedOut case final String unused) ...[
          '--unused-inputs-out',
          unused,
        ],
      ],
      digests: {
        for (final String path in inputs)
          p.normalize(path): Uint8List.fromList(
            sha256.convert(File(path).readAsBytesSync()).bytes,
          ),
      },
    );
  }
}

final class _Fake implements AnalysisSession {
  _Fake(this.files);

  @override
  final int files;
  bool disposed = false;

  @override
  Future<void> dispose() async => disposed = true;
}

/// For a test that compiles many times.
const _long = Timeout(Duration(minutes: 5));

bool _always() => true;
bool _never() => false;

/// Texts of libraries whose classes are made of each other's across files: in
/// `q.dart` a supertype, in `ds` to `du` one import cycle whose classes are
/// asked for from both sides.
final Map<String, List<String>> _inheritanceEditVariants = {
  'q.dart': _supertypeVariants,
  'below.dart': [
    for (final shape in _shapesBelow)
      "import 'q.dart';\nmixin P {\n  int m() => 1;\n}\n$shape\n",
  ],
  'below_dep.dart': [
    for (final shape in _shapesBelow)
      "import 'package:dep/q.dart';\nmixin P {\n  int m() => 1;\n}\n$shape\n",
  ],
  'ds.dart': [
    'class DS {}',
    'class DS { int m() => 1; }',
    "class DS { String m() => ''; }",
    'class DS { int get m => 1; }',
    'class DS { int m(int a) => 1; }',
    'abstract class DS { int m(); int n(); }',
    'class DS { int m() => 1; static int s() => 1; int _p() => 1; }',
    'class DS { void k() {} num m() => 1; }',
    "class DS { @Deprecated('x') int m() => 1; }",
    'class DS<T> { T? m() => null; }',
    'abstract class DS { num call(); set m(int v); }',
  ],
  'dl.dart': [
    '''
import 'ds.dart';
import 'dm.dart';
void use(DB b) { b.k(); b.m(); }
class DC extends DS { int m() => 2; }''',
    '''
import 'ds.dart';
import 'dm.dart';
class DC extends DS { int m() => 2; }
void use(DB b) { b.k(); }''',
    '''
import 'ds.dart';
import 'dm.dart';
class DE { DB? b; int f() => b!.k(); }
class DC extends DS { @override int k() => 3; }''',
    '''
import 'ds.dart';
import 'dm.dart';
void use(DB b) { b.k(); }
abstract class DC implements DS { }
class DF extends DC { }''',
    '''
import 'ds.dart';
import 'dm.dart';
final x = DB().k();
class DC extends DS with DX { }''',
    '''
import 'ds.dart';
import 'dm.dart';
class DA extends DB { }
class DC extends DS { int? n() => null; }''',
  ],
  'dm.dart': [
    '''
import 'dl.dart';
class DB extends DC { int k() => 1; }''',
    '''
import 'dl.dart';
class DB extends DC { String k() => ''; int m() => 1; }''',
    '''
import 'dl.dart';
class DB implements DC { noSuchMethod(i) => null; int k() => 1; }''',
    '''
import 'dl.dart';
import 'ds.dart';
class DB extends DC implements DS { int k() => 1; }''',
  ],
  'dx.dart': [
    'mixin DX { int q() => 1; }',
    'mixin DX { int m() => 1; }',
    '''
import 'ds.dart';
mixin DX on DS { int q() => super.hashCode; }''',
    "mixin DX { String m() => ''; int q() => 1; }",
  ],
  'du.dart': [
    '''
import 'dl.dart';
import 'dm.dart';
int u(DC c, DB b) => b.m() + b.k();''',
    '''
import 'dl.dart';
class DU extends DC { int m() => 1; }''',
    '''
import 'dm.dart';
class DV extends DB { @override int m() => super.m(); }''',
    '''
import 'dm.dart';
void u(DB b) { b.k(); }''',
  ],
};

/// Libraries with a constant `v` that is an error, or uses one.
const _brokenConstants = [
  'const Object v = nothing;',
  'const p = 1;\nconst Object v = p.y;',
  'const Object v = 1 ~/ 0;',
  'Object f() => 1;\nconst Object v = f();',
  "const int v = 's';",
  'const Object v = Nothing();',
  'const Object v = [nothing];',
  'const Object v = <Nothing>[];',
  'const Object v = nothing.y;',
  'const Object v = true ? nothing : 1;',
  "const Object v = 'a'.nothing;",
  'const Object v = -nothing;',
  'const Object v = 1 as String;',
  'const Object v = w;\nconst Object w = v;',
  '@Deprecated(nothing)\nconst Object v = 1;',
  '''
class C {
  const C(this.o);
  final Object o;
}
const Object v = C(nothing);''',
  '''
class C {
  const C([this.o = nothing]);
  final Object o;
}
const Object v = C();''',
  '''
class C {
  const C() : o = nothing;
  final Object o;
}
const Object v = C();''',
  '''
enum E {
  a(nothing);
  const E(this.o);
  final Object o;
}
const Object v = E.a;''',
  '''
class S {
  static const Object s = nothing;
}
const Object v = S.s;''',
  '''
import 'named1.dart' as p;
import 'named2.dart' as p;
const Object v = p.y;''',
  '''
import 'named1.dart' as p;
import 'named2.dart' as p;
const Object v = p.K(1);''',
  '''
import 'named1.dart' deferred as p;
const Object v = p.y;''',
  '''
import 'named1.dart' as p hide y;
const Object v = p.y;''',
];

const _brokenConstantCodes = [
  'ambiguous_import',
  'const_eval_property_access',
  'const_eval_throws_exception',
  'const_initialized_with_non_constant_value',
  'const_initialized_with_non_constant_value_from_deferred_library',
  'const_with_non_const',
  'invalid_assignment',
  'invalid_constant',
  'non_constant_default_value',
  'non_type_as_type_argument',
  'recursive_compile_time_constant',
  'undefined_function',
  'undefined_getter',
  'undefined_identifier',
];

const _constantUser = '''
const int i = v as int;
const Object same = v;
const list = [v];
const bool equal = v == 1;
int how(Object x) => switch (x) {
  v => 1,
  _ => 2,
};
void use() => print(v);
''';

/// Texts of a library whose constants name an import prefix, in an initializer,
/// an annotation and a default value, and of what it imports.
///
/// No default value is an error: what the analyzer finds where the constructor
/// is called depends then on whether it checked the constructor before.
const _prefixEditVariants = <String, List<String>>{
  'named.dart': [
    '''
import 'named1.dart' as p;
$_named''',
    '''
import 'named2.dart' as p;
$_named''',
    '''
import 'named1.dart' as p show K, y;
import 'named2.dart' as p show z;
$_named''',
    '''
import 'named1.dart' as p;
import 'named2.dart' as p hide z;
$_named''',
    '''
import 'named1.dart' as p hide y;
$_named''',
    '''
import 'named1.dart' as p show K, z;
import 'named2.dart' as p show y;
$_named''',
    '''
import 'named1.dart' as p;
${_named}class Hides {
  static const p = D();
  static const Object w = p;
}
''',
    '''
import 'named1.dart' as p;
part 'named_part.dart';
$_named''',
    '''
import 'named2.dart' as p;
part 'named_part.dart';
$_named''',
    '''
import 'named1.dart' as q;
import 'named2.dart' as p;
const Object v = q.y;
const k = q.K(q.z);
class D {
  const D([this.a = q.z]);
  final Object a;
  @q.K(p.y)
  void m() {}
}
''',
    '''
import 'named1.dart' as p;
$_named''',
  ],
  'named1.dart': ['$_named1 1;\n', "$_named1 's';\n"],
  'named2.dart': ["$_named1 's';\n", '$_named1 1;\n'],
  'named_part.dart': [
    "part of 'named.dart';\n\nconst Object more = p.y;\n",
    "part of 'named.dart';\n\nconst int more = p.y;\nconst Object i = 1;\n",
  ],
  'named_user.dart': [_namedUser, '$_namedUser\nint more() => 1;\n'],
};

const _named = '''
const Object v = p.y;
const k = p.K(p.z);
class D {
  const D([this.a = p.z]);
  final Object a;
  @p.K(p.z)
  void m() {}
}
''';

const _named1 = '''
class K {
  const K(this.v);
  final Object v;
}
const z = y;
const y =''';

const _namedUser = '''
import 'named.dart';
import 'named1.dart' as one;
const int i = v as int;
const d = D();
const int byDefault = identical(d, const D(1)) ? 1 : v as int;
const int byClass = identical(k, const one.K(1)) ? 1 : k as int;
void use(D d) => d.m();
int how(Object x) => switch (x) {
  v => 1,
  1 => 2,
  _ => 3,
};
''';

/// Texts of a library with a supertype `Q`, for [_shapesBelow].
final List<String> _supertypeVariants = [
  for (final member in _supertypeMembers)
    'abstract mixin class Q {\n  $member\n}\n',
];

const _supertypeMembers = [
  '',
  "String m() => '';",
  'int m() => 1;',
  'int m();',
  '',
  'int get m => 1;',
  'int m() => 1;',
  'int m([int? more]) => 1;',
  'num m() => 1;',
  "String m() => '';",
  '',
];

/// Classes whose findings depend on a member `m` of `Q`, or on there being none;
/// `P` has one that gives an int.
const _shapesBelow = [
  'abstract class A implements P, Q {}',
  'abstract class A extends Object with P implements Q {}',
  'class A extends Object with P implements Q {}',
  'class A with P, Q {}',
  'class A implements Q {}',
  'abstract class X implements Q {}\nclass A extends X {}',
  'class A with Q {}',
  'class A extends Object with Q {\n  int m() => 1;\n}',
  'class A implements Q {\n  int m() => 1;\n}',
  'class A extends Object with Q {\n  @override\n  int m() => 1;\n}',
  'class A extends Object with Q {\n  @override\n  int m() => super.m();\n}',
  'class A extends Object with Q {\n  int m = 1;\n}',
  'class A extends Object with Q {\n  int f() => super.m();\n}',
  'class A extends Object with Q {\n  int f() => m();\n}',
  'abstract class A extends Object with Q {}\nint f(A a) => a.m();',
  'abstract class A implements P, Q {\n  m();\n}',
  'enum A with Q { x }',
  'enum A with P implements Q { x }',
  '''
class R implements Q {
  int m() => 1;
}
extension type A(R r) implements Q {}''',
  'extension type A(Never r) implements P, Q {}',
  'mixin A on P, Q {}',
  'mixin A on Q {\n  int f() => super.m();\n}',
  '''
class N {
  @override
  dynamic noSuchMethod(Invocation i) => 1;
}
class A extends N implements Q {}''',
  '''
abstract class X implements Q {}
abstract class A extends X implements P {}''',
  '''
abstract class A implements P, Q {}
abstract class A2 extends A {
  int k() => 1;
}''',
];

/// The number after `[name]=` in a worker timing [line].
int _count(String line, String name) =>
    int.parse(RegExp('\\b$name=(\\d+)').firstMatch(line)!.group(1)!);

/// Checks that [partial] and [all], each built from [before], differ only in
/// what the new IDs are: both keep the same old ones, and where one has a
/// new ID so has the other, the same one wherever the first repeats it.
void _expectSameManifests(
  Map<Uri, Uint8List> before,
  Map<Uri, Uint8List> partial,
  Map<Uri, Uint8List> all,
) {
  final Set<ManifestItemId> old = {
    for (final Uint8List bytes in before.values) ..._manifestParts(bytes).ids,
  };
  final paired = <ManifestItemId, ManifestItemId>{};
  for (final MapEntry(key: uri, value: bytes) in all.entries) {
    final ({List<int> body, List<ManifestItemId> ids}) want = _manifestParts(
      bytes,
    );
    final ({List<int> body, List<ManifestItemId> ids}) got = _manifestParts(
      partial[uri]!,
    );
    expect(got.body, want.body, reason: 'the manifest of $uri');
    expect(got.ids, hasLength(want.ids.length), reason: '$uri');
    for (var i = 0; i < want.ids.length; i++) {
      final ManifestItemId wanted = want.ids[i];
      final ManifestItemId id = got.ids[i];
      if (old.contains(wanted) || old.contains(id)) {
        expect(id, wanted, reason: 'an ID of $uri');
      } else {
        expect(paired[id] ??= wanted, wanted, reason: 'a new ID of $uri');
      }
    }
  }
}

/// A manifest's bytes but for its hash, which the IDs change, and its IDs in
/// the order the bytes name them.
({List<int> body, List<ManifestItemId> ids}) _manifestParts(Uint8List bytes) {
  final reader = BinaryReader(bytes)..initFromTableTrailer();
  final int idsAt = ByteData.sublistView(bytes).getUint32(bytes.length - 8);
  reader.offset = idsAt;
  final List<ManifestItemId> ids = ManifestIdTableBuilder.readTable(reader);
  final hash = BinaryWriter();
  LibraryManifest.fromBytes(bytes).hashForRequirements.write(hash);
  return (
    body: [
      ...bytes.sublist(0, idsAt - hash.takeBytes().length),
      ...bytes.sublist(reader.offset, bytes.length - 8),
    ],
    ids: ids,
  );
}

Uint8List _encodeWorkRequest(
  int requestId,
  List<String> arguments,
  Map<String, Uint8List> inputs,
) {
  final body = WorkerWriter();
  for (final arg in arguments) {
    final Uint8List bytes = utf8.encode(arg);
    body
      ..varint((1 << 3) | 2)
      ..varint(bytes.length)
      ..raw(bytes);
  }
  for (final MapEntry<String, Uint8List> e in inputs.entries) {
    final Uint8List pathBytes = utf8.encode(e.key);
    final nested = WorkerWriter()
      ..varint((1 << 3) | 2)
      ..varint(pathBytes.length)
      ..raw(pathBytes)
      ..varint((2 << 3) | 2)
      ..varint(e.value.length)
      ..raw(e.value);
    final Uint8List nestedBytes = nested.takeBytes();
    body
      ..varint((2 << 3) | 2)
      ..varint(nestedBytes.length)
      ..raw(nestedBytes);
  }
  body
    ..varint((3 << 3) | 0)
    ..varint(requestId);
  final Uint8List payload = body.takeBytes();
  return (WorkerWriter()
        ..varint(payload.length)
        ..raw(payload))
      .takeBytes();
}

({int exitCode, String output}) _decodeWorkResponse(Uint8List frame) {
  final r = WorkerReader(frame);
  var exitCode = 0;
  var output = '';
  while (!r.isDone) {
    final int tag = r.varint();
    switch (tag >> 3) {
      case 1:
        exitCode = r.varint();
      case 2:
        output = r.string();
      default:
        r.skip(tag & 7);
    }
  }
  return (exitCode: exitCode, output: output);
}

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
  // Create parent dir only if lock file already exists; if lock was deleted,
  // caller expects lock path to be free (not held by any process).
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

/// Ends a [_startLockHolder] process so that its lock is released.
///
/// Closing stdin ends the holder's `stdin.drain`, so it exits without
/// unlocking, as a crashed worker would. Killing is not enough on Windows:
/// the `dart` launcher runs the script in a `dartvm` child, which
/// `Process.kill` leaves running with the lock still held.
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

/// A library of package `dep` with a getter `o` of [type], from the library
/// of that name.
String _getterOf(String type) =>
    "import '${type.toLowerCase()}.dart';\n$type get o => $type();\n";

/// A library that uses what [apiEditVariants] declare.
const String _variantsUser = """
import 'package:dep/alias.dart';
import 'package:dep/barrel2.dart';
import 'package:dep/clashed.dart';
import 'package:dep/deep.dart';
import 'package:dep/etype.dart';
import 'package:dep/leaf.dart';
import 'package:dep/mix.dart';
import 'package:dep/sealed.dart';
import 'package:dep/uses.dart';

int useLeaf(Leaf l) => l.m();
num useBoth(Both b) => b.m();
int useBase(Base b) => b.e;
int useMix(App v) => v.x();
int useConst(K k) => a + b + d;
int useType(Et t) => t.m();
int useSealed(S s) => switch (s) { S1() => 1 };
Leaf useAlias(Leaf l) => fn!(l);
int useClashed(Clashed c) => c.m();
void useDefault() => f();
""";

final class _SessionCountingProvider implements fs.ResourceProvider {
  _SessionCountingProvider(this._delegate);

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
  fs.File getFile(String path) =>
      _SessionCountingFile(this, _delegate.getFile(path));

  @override
  fs.Folder getFolder(String path) =>
      _SessionCountingFolder(this, _delegate.getFolder(path));

  @override
  fs.Link getLink(String path) => _delegate.getLink(path);

  @override
  fs.Resource getResource(String path) => switch (_delegate.getResource(path)) {
    final fs.File f => _SessionCountingFile(this, f),
    final fs.Folder d => _SessionCountingFolder(this, d),
    final fs.Resource other => other,
  };

  @override
  fs.Folder? getStateLocation(String pluginId) =>
      _delegate.getStateLocation(pluginId);
}

final class _SessionCountingFolder
    with BoundedFolderForwards
    implements fs.Folder {
  const _SessionCountingFolder(this._provider, this._delegate);

  final _SessionCountingProvider _provider;
  final fs.Folder _delegate;

  @override
  fs.Folder get folderDelegate => _delegate;

  @override
  fs.ResourceProvider get folderProvider => _provider;

  @override
  fs.Folder wrapFolder(fs.Folder folder) =>
      _SessionCountingFolder(_provider, folder);

  @override
  fs.File wrapFile(fs.File file) => _SessionCountingFile(_provider, file);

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
        _SessionCountingFolder(_provider, child)
      else if (child is fs.File)
        _SessionCountingFile(_provider, child)
      else
        child,
  ];

  @override
  bool isOrContains(String path) => _delegate.isOrContains(path);
}

final class _SessionCountingFile with BoundedFileForwards implements fs.File {
  const _SessionCountingFile(this._provider, this._delegate);

  final _SessionCountingProvider _provider;
  final fs.File _delegate;

  @override
  fs.File get fileDelegate => _delegate;

  @override
  fs.Folder wrapFolder(fs.Folder folder) =>
      _SessionCountingFolder(_provider, folder);

  @override
  fs.File wrapFile(fs.File file) => _SessionCountingFile(_provider, file);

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
