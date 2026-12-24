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

  // What the check of a class finds of its supertypes, which it does not ask
  // for by name: where they are, and how they get to it.
  for (final fine in [false, true]) {
    for (final fromDep in [false, true]) {
      test(
        'finds what an edit of a supertype means for the classes below it '
        '(fine-grained dependencies: $fine, in a dependency: $fromDep)',
        timeout: const Timeout(Duration(minutes: 3)),
        () async {
          final cache = AnalysisCache(
            maxBytes: 256 << 20,
            sessionMinFiles: 1,
            storeMinInputs: 0,
            fineDependencies: fine,
          );
          addTearDown(cache.clear);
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
          for (final (int step, String member) in const [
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
          ].indexed) {
            printOnFailure('step $step: $member');
            final text = 'abstract mixin class Q {\n  $member\n}\n';
            if (fromDep) {
              await summarizeLibraries(dep, {'q.dart': text});
            } else {
              t.files['q.dart'] = text;
            }
            final _Run r = await runBoth(t, cache);
            if (step > 0 && fine) {
              expect(r.timing, matches('session=(hit|swapped)'));
            }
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
