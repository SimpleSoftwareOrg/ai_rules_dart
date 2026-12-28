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

import 'package:analyzer/dart/analysis/results.dart'
    show LibraryElementResult, SomeLibraryElementResult;
import 'package:analyzer/dart/ast/ast.dart' show ConstructorInitializer;
import 'package:analyzer/dart/element/element.dart'
    show ElementAnnotation, Metadata;
import 'package:analyzer/file_system/file_system.dart' as fs;
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/src/binary/binary_reader.dart' show BinaryReader;
import 'package:analyzer/src/binary/binary_writer.dart' show BinaryWriter;
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart'
    show AnalysisContextCollectionImpl;
import 'package:analyzer/src/dart/analysis/driver.dart'
    show AnalysisDriver, testFineAfterLibraryAnalyzerHook;
import 'package:analyzer/src/dart/element/element.dart'
    show
        ConstructorFragmentImpl,
        FragmentImpl,
        LibraryElementImpl,
        LibraryExportImpl,
        LibraryFragmentImpl,
        LibraryImportImpl,
        PartIncludeImpl,
        TypeAliasFragmentImpl,
        VariableFragmentImpl;
import 'package:analyzer/src/fine/library_manifest.dart' show LibraryManifest;
import 'package:analyzer/src/fine/manifest_id.dart'
    show ManifestIdTableBuilder, ManifestItemId;
import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:path/path.dart' as p;
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:rules_dart_worker/worker_tool_fs.dart';
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analysis_session_test_support.dart';
import 'analyzer_summary.dart';
import 'api_edit_variants.dart';
import 'bundle_manifests.dart';
import 'lib/worker_timing.dart';
import 'summary_offsets.dart';

/// The texts of a dependency's libraries and of a target's files.
typedef _Sources = ({Map<String, String> libraries, Map<String, String> files});

/// A request after edits of some libraries of its dependency and [files].
typedef _Ask = Future<RequestRun> Function({
  String? libP,
  String? libQ,
  String? libX,
  Map<String, String> files,
});

/// Where a constant may stand, for [_randomConstant] in place of each `#`.
const _constantPlaces = [
  'const c = #;',
  'const Object? c = #;',
  'class Z {\n  static const s = #;\n}\nconst c = Z.s;',
  '''
class Z {
  final Object? o;
  const Z([this.o = #]);
}
const c = Z();''',
  'class Z {\n  const Z() : assert(#);\n}\nconst c = Z();',
  'class Z extends K {\n  const Z() : super(#);\n}\nconst c = Z();',
  '''
enum Z {
  q(#);

  final Object? o;
  const Z(this.o);
}
const c = Z.q;''',
  '@K(#)\nint z(@K(#) int a) => 1;\nconst c = 1;',
  '@K(#)\nconst c = 1, d = 2;',
];

/// An expression as it may be written for a constant, right or wrong. `X` and
/// `y` are names that two imports have, `E` is an extension.
String _randomConstant(Random random, [int depth = 3]) {
  String pick(List<String> of) => of[random.nextInt(of.length)];
  if (depth == 0 || random.nextInt(6) == 0) {
    return pick(const [
      '1',
      "'a'",
      'true',
      'n',
      'p.n',
      'V.a',
      'X.s',
      'X()',
      'y()',
      'E(1).g',
      'K()',
      '<int Function<T>(T)>{}',
    ]);
  }
  String next() => _randomConstant(random, depth - 1);
  String call() => '${pick(const ['K', 'p.K', 'X', 'y', 'E'])}(${next()})';
  return switch (random.nextInt(12)) {
    0 || 1 => call(),
    2 || 3 => '${call()}.${pick(const ['g', 'o', 'hashCode'])}',
    4 => '(await ${call()})${pick(const ['', '.g', '.hashCode'])}',
    5 => '(${next()}) ? (${next()}) : (${next()})',
    6 => '[${next()}, ${next()}]',
    7 => '{${next()}: ${next()}}',
    8 => '(${next()}, q: ${next()})',
    9 => "'\${${next()}}'",
    10 => '<int Function<T>(T)>[${next()}]',
    _ => '(${next()}) as ${pick(const ['int', 'K', 'X'])}',
  };
}

void main() {
  setUpRequests(
    () => Directory.systemTemp.createTempSync('analysis_session_test'),
  );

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
    final RequestTarget t = target('body')..files.addAll(chain('b', 20));
    final RequestRun first = await runBoth(t, cache);
    expect(first.code, 0, reason: first.printed);
    expect(first.timing, contains('session=new'));

    t.files['f3.dart'] = t.files['f3.dart']!.replaceFirst('+ 1;', '+ 2;');
    final RequestRun second = await runBoth(t, cache);
    expect(second.timing, contains('session=hit'));
    expect(second.timing, contains('changed=1'));
    expect(second.timing, contains('puts=1'));

    // Nothing changed: nothing is resolved again.
    final RequestRun third = await runBoth(t, cache);
    expect(third.timing, contains('session=hit'));
    expect(third.timing, contains('changed=0'));
    expect(third.timing, contains('puts=0'));
  });

  test('a session reports a new error and its fix', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final RequestTarget t = target('error')..files.addAll(chain('e', 5));
    expect((await runBoth(t, cache)).code, 0);

    final String clean = t.files['f2.dart']!;
    t.files['f2.dart'] = '$clean\nint broken() => "text";\n';
    final RequestRun broken = await runBoth(t, cache);
    expect(broken.code, isNot(0));
    expect(broken.printed, contains('return_of_invalid_type'));
    expect(broken.timing, contains('session=hit'));

    // An API edit elsewhere: the error stays.
    t.files['f4.dart'] = '${t.files['f4.dart']!}\nint more() => 1;\n';
    expect((await runBoth(t, cache)).code, isNot(0));

    t.files['f2.dart'] = clean;
    final RequestRun fixed = await runBoth(t, cache);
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
    final RequestTarget t = target('stub_reopen')
      ..named = true
      ..extraPackages.add('pkg\tdep\t../dep\t3.0\t')
      ..summaries.add(p.join(dep.path, 'dep.sum'))
      ..options =
          'linter:\n'
          '  rules:\n'
          '    depend_on_referenced_packages: true\n'
      ..files['a.dart'] = 'int x() => 1;\n';
    final RequestRun first = await runBoth(t, cache);
    expect(first.code, 0, reason: first.printed);
    expect(first.timing, contains('session=new'));

    t.files['a.dart'] = "import 'package:dep/d.dart';\nint x() => answer();\n";
    final RequestRun second = await runBoth(t, cache);
    expect(second.code, 0, reason: second.printed);
    expect(second.printed, isNot(contains('depend_on_referenced_packages')));
    expect(second.timing, contains('reopen=pubspec_stubs'));

    t.files['a.dart'] =
        "import 'package:dep/d.dart';\nint x() => answer() + 1;\n";
    final RequestRun third = await runBoth(t, cache);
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
        final RequestTarget t = target('throws')..files.addAll(chain('h', 5));
        expect((await runBoth(t, cache)).code, 0);

        final String clean = t.files['f2.dart']!;
        t.files['f2.dart'] = '$clean\n$throwing\n';
        final RequestRun broken = await run(t, cache: cache);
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
    final RequestTarget t = target('fine')
      ..files.addAll(chain('d', 6))
      ..files['f6.dart'] =
          "import 'f0.dart';\nimport 'f1.dart';\n"
          'int dF6() => dF1() + dF0();\n';
    expect((await runBoth(t, cache)).code, 0);
    final String first = t.files['f0.dart']!;

    // An added declaration no other library uses.
    t.files['f0.dart'] = '$first\nint unused() => 1;\n';
    final RequestRun added = await runBoth(t, cache);
    expect(added.code, 0, reason: added.printed);
    expect(added.timing, contains('session=hit'));

    // A changed return type the others use.
    t.files['f0.dart'] = first.replaceFirst(
      'int dF0()',
      "String dF0() => '1';\nint dG0()",
    );
    final RequestRun retyped = await runBoth(t, cache);
    expect(retyped.code, isNot(0));
    expect(retyped.printed, contains('f1.dart'));

    // A renamed declaration the others use.
    t.files['f0.dart'] = first.replaceFirst('dF0()', 'dH0()');
    final RequestRun renamed = await runBoth(t, cache);
    expect(renamed.code, isNot(0));
    expect(renamed.printed, contains('f6.dart'));

    // An added declaration that makes another library's import ambiguous.
    t.files['f0.dart'] = '$first\nint dF1() => 0;\n';
    final RequestRun ambiguous = await runBoth(t, cache);
    expect(ambiguous.code, isNot(0));
    expect(ambiguous.printed, contains('ambiguous_import'));

    t.files['f0.dart'] = first;
    final RequestRun back = await runBoth(t, cache);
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
    final RequestTarget t = target('fuser')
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
    final RequestRun added = await runBoth(t, cache);
    expect(added.code, 0, reason: added.printed);
    expect(added.timing, contains('session=swapped'));
    expect(timingCount(added.timing, 'misses'), 0, reason: added.timing);

    // A changed return type a library uses.
    await summarizeDep(
      dep,
      first.replaceFirst('int answer() => 42', "String answer() => '42'"),
    );
    final RequestRun retyped = await runBoth(t, cache);
    expect(retyped.code, isNot(0));
    expect(retyped.printed, contains('u0.dart'));

    // A renamed member a library uses.
    await summarizeDep(dep, first.replaceFirst('get v', 'get w'));
    final RequestRun renamed = await runBoth(t, cache);
    expect(renamed.code, isNot(0));
    expect(renamed.printed, contains('u1.dart'));

    // An added declaration that makes a library's imports ambiguous.
    await summarizeDep(dep, '${first}int other() => 1;\n');
    final RequestRun ambiguous = await runBoth(t, cache);
    expect(ambiguous.code, isNot(0));
    expect(ambiguous.printed, contains('ambiguous_import'));

    await summarizeDep(dep, first);
    final RequestRun back = await runBoth(t, cache);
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
      final RequestTarget t = target('muser$seed')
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
        // While it declares a name twice, all are built.
        now['clash.dart'] = apiEditVariants['clash.dart']!.first;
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
        final Map<String, String> users = {
          for (final MapEntry(:key, :value) in userEditVariants.entries)
            key: value[0],
        };
        final RequestTarget t = target('suser$fine$seed')
          ..files.addAll({
            ...severalUsers(users),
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
        _Sources beforeLast = (libraries: {...now}, files: {...users});
        for (var step = 0; step < 30; step++) {
          final edits = <String>[];
          final int kind = random.nextInt(6);
          final _Sources last = (libraries: {...now}, files: {...users});
          if (kind == 5) {
            edits.add('undo');
            now.addAll(beforeLast.libraries);
            users.addAll(beforeLast.files);
            await summarizeLibraries(dep, now);
          }
          beforeLast = last;
          if (kind < 3) {
            edits.add(edit(apiEditVariants, now));
            await summarizeLibraries(dep, now);
          }
          if (kind > 1 && kind < 5) {
            edits.add(edit(userEditVariants, users));
          }
          if (kind == 4) edits.add(edit(userEditVariants, users));
          t.files.addAll(severalUsers(users));
          printOnFailure('step $step\n${edits.join('\n')}');
          final RequestRun r = await runBoth(t, cache);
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
      final RequestTarget t = target('hierarchy$fine')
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
      Future<RequestRun> compare() async {
        classHierarchyByLibrary = true;
        final RequestRun indexed = await run(t, cache: cache);
        classHierarchyByLibrary = false;
        final RequestRun analyzers = await run(t);
        classHierarchyByLibrary = true;
        expect(indexed.code, analyzers.code, reason: indexed.printed);
        expect(indexed.printed, analyzers.printed);
        expect(indexed.stamp, analyzers.stamp);
        return indexed;
      }

      final RequestRun conflicting = await compare();
      expect(conflicting.printed, contains('conflicting_generic_interfaces'));

      // Supertypes change in the library the others extend: the session
      // forgets its classes' hierarchies and computes them again.
      t.files['i.dart'] = t.files['i.dart']!.replaceFirst(
        'J implements I<String>',
        'J implements I<int>',
      );
      final RequestRun consistent = await compare();
      expect(consistent.code, 0, reason: consistent.printed);
      expect(consistent.timing, contains('session=hit'));

      t.files['a.dart'] = t.files['a.dart']!.replaceFirst('I<int>', 'I<num>');
      final RequestRun moved = await compare();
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
    final RequestTarget t = target('reuse')..files.addAll(chain('r', 6));
    expect((await runBoth(t, cache)).code, 0);

    // A body edit of the last library: the others are reused.
    t.files['f5.dart'] = t.files['f5.dart']!.replaceFirst('+ 1;', '+ 2;');
    final RequestRun body = await runBoth(t, cache);
    expect(body.timing, contains('reused=5'));

    // An API edit of the first breaks the second, which is asked again.
    final String first = t.files['f0.dart']!;
    t.files['f0.dart'] = first.replaceFirst('rF0()', 'rG0()');
    final RequestRun broken = await runBoth(t, cache);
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
    final RequestTarget t = target('refused')..files.addAll(chain('q', 4));
    expect((await runBoth(t, cache)).code, 0);

    final String third = t.files['f3.dart']!;
    t.files['f0.dart'] = t.files['f0.dart']!.replaceFirst('qF0()', 'qG0()');
    t.files['f3.dart'] = "import 'file:///etc/hosts';\n$third";
    expect((await runBoth(t, cache)).code, isNot(0));

    // Only the refused file changes back: the first's API edit still breaks
    // the second.
    t.files['f3.dart'] = third;
    final RequestRun broken = await runBoth(t, cache);
    expect(broken.code, isNot(0));
    expect(broken.printed, contains('f1.dart'));
  });

  test("a body edit of a part asks again for its library's files", () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final RequestTarget t = target('part')
      ..files.addAll({
        'lib.dart':
            "part 'part.dart';\n\nint _helper() => 1;\n\nint pub() => 2;\n",
        'part.dart': "part of 'lib.dart';\n\nint usePart() => _helper();\n",
      });
    expect((await runBoth(t, cache)).code, 0);

    t.files['part.dart'] = "part of 'lib.dart';\n\nint usePart() => 3;\n";
    final RequestRun unused = await runBoth(t, cache);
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
    final RequestTarget t = target(name)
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
    RequestRun asked = await ask(files: {'h.dart': '${hub}int more() => 1;\n'});
    expect(timingCount(asked.timing, 'affected'), 1);

    // Also when another library they use changed before it was undone.
    const more = '${hub}int more() => 1;\n';
    expect((await ask(files: {'h.dart': 'bool h() => true;\n'})).code, 1);
    expect((await ask(files: {'h.dart': 'num? h() => 1;\n'})).code, 1);
    await ask(libP: 'class P {\n  int m() => 1;\n}\nint unused() => 1;\n');
    final RequestRun undone = await ask(files: {'h.dart': more});
    expect(undone.code, 0);
    expect(timingCount(undone.timing, 'misses'), 0);
    asked = await ask(files: {'h.dart': '${hub}int other() => 1;\n'});
    expect(timingCount(asked.timing, 'affected'), 1);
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
    expect(timingCount((await ask(libP: unused)).timing, 'affected'), 0);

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
    final RequestRun asked = await ask(libP: 'class P {\n  int m() => 1;\n}\n');
    expect(timingCount(asked.timing, 'affected'), 1);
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
    final RequestRun broken = await ask(
      libP: 'class P {\n  num m() => 1;\n}\n',
    );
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
    final RequestRun broken = await ask(
      libQ: 'class Q {\n  num m() => 1;\n}\n',
    );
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
      final RequestTarget t = target('reached$fine')
        ..files.addAll({
          'used.dart': 'int used() => 1;\n',
          'lib.dart': "import 'used.dart';\n\npart 'part.dart';\n",
          'part.dart': "part of 'lib.dart';\n\nint use() => used();\n",
        });
      expect((await runBoth(t, cache)).code, 0);
      t.files['used.dart'] = 'num used() => 1;\n';
      final RequestRun broken = await runBoth(t, cache);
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
      final RequestTarget t = target('included$fine')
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
      final RequestRun library = await runBoth(t, cache);
      expect(library.printed, contains('part_of_non_part'));
      expect(library.timing, contains('session=hit'));
      t.files['file.dart'] = other;
      expect(
        (await runBoth(t, cache)).printed,
        contains('part_of_different_library'),
      );
    });
  }

  test('a session checks a changed file against the guard again, and keeps '
      'failing until it is fixed', () async {
    final AnalysisCache cache = newCache();
    addTearDown(cache.clear);
    final RequestTarget t = target('guard')..files.addAll(chain('g', 5));
    expect((await runBoth(t, cache)).code, 0);

    final String clean = t.files['f1.dart']!;
    t.files['f1.dart'] = "import '../../../../../../host.dart';\n$clean";
    final RequestRun refused = await runBoth(t, cache);
    expect(refused.code, isNot(0));
    expect(refused.printed, contains('is not a declared input'));
    // The message names the request's project, not the session's, spelled
    // with `/` as guard findings are on every platform.
    expect(refused.printed, contains(t.project.replaceAll(r'\', '/')));

    // Another file changes; the refused one did not.
    t.files['f3.dart'] = t.files['f3.dart']!.replaceFirst('+ 1;', '+ 3;');
    final RequestRun still = await runBoth(t, cache);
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
      final RequestTarget t = target('options')..files.addAll(chain('o', 3));
      t.files['f0.dart'] = "void log() { print('x'); }\n";
      final RequestRun linted = await runBoth(t, cache);
      expect(linted.printed, contains('avoid_print'));

      t.options = 'linter:\n  rules: []\n';
      final RequestRun unlinted = await runBoth(t, cache);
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
    final RequestTarget t = target('user')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..summaries.add(p.join(dep.path, 'dep.sum'));
    expect((await runBoth(t, cache)).code, 0);

    await summarize('int question() => 42;\n');
    final RequestRun after = await runBoth(t, cache);
    expect(after.code, isNot(0));
    expect(after.printed, contains('undefined_function'));
    expect(after.timing, contains('swap=changed:dep.sum'));
    expect(after.timing, contains('session=swapped'));

    // The session answers the next edit.
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nint use() => question();\n";
    final RequestRun fixed = await runBoth(t, cache);
    expect(fixed.code, 0, reason: fixed.printed);
    expect(fixed.timing, contains('session=hit'));

    // A summary and an own file change together: the new context reads
    // the own file again, not what the session read before.
    await summarize('int question() => 42;\nint answer() => 7;\n');
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\n"
        'int use() => answer() + question();\n'
        'String bad() => use();\n';
    final RequestRun both = await runBoth(t, cache);
    expect(both.printed, contains('return_of_invalid_type'));
    expect(both.timing, contains('session=swapped'));

    // A summary and an own file change together; the own file is refused.
    await summarize('int answer() => 42;\n');
    t.files['u.dart'] =
        "import '../../../../../../host.dart';\n"
        "import 'package:dep/d.dart';\nint use() => answer();\n";
    final RequestRun refused = await runBoth(t, cache);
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
    final RequestRun grown = await runBoth(t, cache);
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
    final RequestRun swapped = await runBoth(t, cache);
    expect(swapped.printed, contains('return_of_invalid_type'));
    expect(swapped.timing, contains('session=swapped'));
    beforeSwapCheckForTesting = (AnalysisDriver driver) {
      beforeSwapCheckForTesting = null;
      driver.clearLibraryContext();
    };
    addTearDown(() => beforeSwapCheckForTesting = null);
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nint use() => answer() + 1;\n";
    final RequestRun stale = await runBoth(t, cache);
    expect(stale.printed, contains('argument_type_not_assignable'));
    expect(stale.timing, contains('reopen=stale'));
    expect(stale.timing, contains('session=new'));

    // The new session reads the bundle as it is now.
    t.files['u.dart'] =
        "import 'package:dep/d.dart';\nint use() => answer().length;\n";
    final RequestRun next = await runBoth(t, cache);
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

    final RequestTarget t = target('swap_reads_user')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..summaries.add(depSumPath);

    final spy1 = _SessionCountingProvider(PhysicalResourceProvider.INSTANCE);
    final RequestRun cold = await run(t, cache: cache, resourceProvider: spy1);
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
    final RequestRun swapped = await run(t, cache: cache);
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
    final RequestTarget analyzeTarget = target('once_analyze_target')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..summaries.addAll([usedSum, unusedSum])
      ..unusedOut = analyzeUnusedOut;
    final spyAnalyze = _SessionCountingProvider(
      PhysicalResourceProvider.INSTANCE,
    );
    final RequestRun analyzeRun = await run(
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
        sdkDir.path,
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
      final RequestTarget t = target('swap_unused')
        ..files['u.dart'] =
            "import 'package:dep/d.dart';\nint use() => answer();\n"
        ..files['v.dart'] = 'int v() => 1;\n'
        ..summaries.add(p.join(dep.path, 'dep.sum'))
        ..unusedOut = unusedFile;

      final RequestRun opened = await runBoth(t, cache);
      expect(opened.timing, contains('session=new'));
      expect(File(unusedFile).readAsStringSync(), isEmpty);

      await summarizeDep(dep, 'int answer() => 43;\nint extra() => 1;\n');
      final RequestRun swapped = await runBoth(t, cache);
      expect(swapped.timing, contains('swap=changed:dep.sum'));
      expect(swapped.timing, contains('session=swapped'));
      expect(File(unusedFile).readAsStringSync(), isEmpty);

      // Dropping below sessionMinFiles falls back to sessionless _analyze on
      // the same swapped salt; hitting store must keep unused-inputs empty.
      t.files.remove('v.dart');
      final RequestRun afterDrop = await run(t, cache: cache);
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
    final RequestTarget t = target('opened_bundles_analyze')
      ..files['u.dart'] =
          "import 'package:dep/d.dart';\nint use() => answer();\n"
      ..files['v.dart'] = 'int v() => 1;\n'
      ..summaries.add(depSum)
      ..unusedOut = p.join(tmp.path, 'opened_bundles_analyze.unused');
    final RequestRun analyzeRun = await run(t, cache: analyzeCache);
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
          sdkDir.path,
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
    final RequestTarget t = target('nodigests')..files.addAll(chain('n', 3));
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

  test('sees a finding where a constant of another file moved it', () async {
    for (final (int i, String declaration) in misplacedClasses.indexed) {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
      );
      final RequestTarget t = target('misplaced_$i');
      for (final (int j, below) in [0, 60, 90, 0].indexed) {
        t.files.addAll(misplacedConstant(declaration, below: below));
        final RequestRun r = await runBoth(t, cache);
        expect(r.timing, contains('session=${j == 0 ? 'new' : 'hit'}'));
        expect(r.code, below == 0 ? 0 : 1, reason: r.printed);
      }
      await cache.clear();
    }
  }, timeout: longTest);

  for (final fine in [false, true]) {
    test('sees an edited constant of any form of class, fine: $fine', () async {
      for (final (int i, ConstantShape shape) in constantShapes.indexed) {
        final cache = AnalysisCache(
          maxBytes: 256 << 20,
          sessionMinFiles: 1,
          storeMinInputs: 0,
          fineDependencies: fine,
        );
        final RequestTarget t = target('constant_${fine}_$i')
          ..files.addAll(constantUsers(shape));
        for (final (int j, type) in ['K', 'I', 'K'].indexed) {
          t.files['c.dart'] = constantLibrary(shape, type);
          final RequestRun r = await runBoth(t, cache);
          expect(r.timing, contains('session=${j == 0 ? 'new' : 'hit'}'));
          // The edit is one every user sees.
          for (final String user in constantReports(shape)) {
            expect(
              r.printed,
              type == 'I'
                  ? contains(errorIn(user))
                  : isNot(contains(errorIn(user))),
              reason: '$shape',
            );
          }
        }
        await cache.clear();
      }
    }, timeout: longTest);
  }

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
      final RequestTarget t = target('small')..files.addAll(chain('s', 3));
      final RequestRun first = await runBoth(t, cache);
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
        final RequestTarget small = target('small_many_digests')
          ..files.addAll(chain('s', 2));
        for (var i = 0; i < 100; i++) {
          final digestFile = File(p.join(small.dir, 'in', 'dep_$i.digest'))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('package:dep_$i/d.dart\t0123456789abcdef\n');
          small.digests.add(digestFile.path);
        }
        final RequestRun smallRun = await runBoth(small, cache);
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
        final RequestTarget large = target('ten_own_files')
          ..files.addAll(chain('k', 10));
        final RequestRun first = await runBoth(large, cache);
        expect(first.code, 0, reason: first.printed);
        expect(first.timing, contains('session=new'));
        expect(cache.sessions!.length, 1);

        large.files['f9.dart'] = large.files['f9.dart']!.replaceFirst(
          '1;',
          '2;',
        );
        final RequestRun second = await runBoth(large, cache);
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
        takeAnalysisCacheFlags(['--experimental-analysis-fine-dependencies'])!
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
          '--experimental-analysis-fine-dependencies',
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
      final RequestTarget t = target('stable')..files.addAll(chain('s', 4));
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
      final RequestRun reopened = await runBoth(t, cache);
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
      final RequestTarget t = target('eof_worker')..files.addAll(chain('w', 4));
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
      final RequestTarget t = target('short_worker')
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
      final RequestTarget t = target('gate_short_worker')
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
      final RequestTarget cleanTarget = target('gate_zero_worker')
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
      // Not `s.1`: the first registry of a process takes the first free name,
      // so in a random order it may take the name of the folder it cleaned.
      final String deadSlot = p.join(analyzeRoot, 's.2');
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
      final RequestTarget userTarget = target('sdk_dedup_user')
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
      final RequestTarget cleanTarget = target('rss_target')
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

    test('the log names why a summary was not replayed or recorded', () async {
      final worker = _TimedWorker(tmp.createTempSync('named_worker').path);
      final files = {'a.dart': 'int a() => 1;\n', 'b.dart': 'int b() => 1;\n'};
      final String first = await worker.summarize('named', files);
      expect(first, contains('missed=no-record'));
      expect(first, contains('record=kept records=1'));
      expect(
        await worker.summarize('named', files, digests: false),
        contains('record=no-digest'),
      );
      files['a.dart'] = 'num a() => 1;\n';
      expect(await worker.summarize('named', files), contains('missed=api'));
      await worker.summarize('other', files);
      await worker.idled();
      expect(
        worker.printed,
        contains('idle-trim: recorded summaries dropped: 1'),
      );
      expect(
        await worker.summarize('named', files),
        contains('missed=no-record'),
      );
      await worker.close();
    });

    test(
      'a body edit after an idle spell is answered from the record',
      () async {
        final worker = _TimedWorker(tmp.createTempSync('idle_worker').path);
        final files = {
          'a.dart': 'int a() => 1;\n',
          'b.dart': 'int b() => 1;\n',
        };
        await worker.summarize('idle', files);
        await worker.idled();
        files['a.dart'] = 'int a() => 2;\n';
        expect(await worker.summarize('idle', files), contains('replay=hit'));
        await worker.idled();
        files['a.dart'] = 'num a() => 2;\n';
        expect(await worker.summarize('idle', files), contains('missed=api'));
        await worker.close();
      },
    );

    test(
      'a worker over its limit answers a body edit from the record',
      () async {
        final worker = _TimedWorker(
          tmp.createTempSync('pressed_worker').path,
          flags: ['--analysis-max-rss-mb=100'],
          currentRssBytes: () => 150 << 20,
        );
        final files = {
          'a.dart': 'int a() => 1;\n',
          'b.dart': 'int b() => 1;\n',
        };
        expect(await worker.summarize('pressed', files), contains('max-rss'));
        for (final body in [2, 3]) {
          files['a.dart'] = 'int a() => $body;\n';
          final String line = await worker.summarize('pressed', files);
          expect(line, allOf(contains('replay=hit'), contains('max-rss')));
        }
        files['a.dart'] = 'num a() => 3;\n';
        expect(
          await worker.summarize('pressed', files),
          contains('missed=api'),
        );
        await worker.close();
      },
    );

    test(
      'a worker over its limit keeps a large package open after a replay',
      () async {
        final worker = _TimedWorker(
          tmp.createTempSync('large_pressed_worker').path,
          flags: ['--analysis-max-rss-mb=100'],
          currentRssBytes: () => 150 << 20,
        );
        final files = {
          'a.dart': 'int a() => 1;\n',
          'large.dart': "const large = '${'x' * (17 << 20)}';\n",
        };
        await worker.summarize('large', files);
        for (final body in [2, 3]) {
          files['a.dart'] = 'int a() => $body;\n';
          final String line = await worker.summarize('large', files);
          expect(line, allOf(contains('replay=hit'), contains('max-rss')));
        }
        files['a.dart'] = 'num a() => 3;\n';
        expect(
          await worker.summarize('large', files),
          allOf(contains('missed=api'), contains('session=hit')),
        );
        await worker.close();
      },
      skip: Platform.isWindows
          ? 'summary sessions are disabled on Windows'
          : false,
    );

    test('runSingleRequest strips --analysis-max-rss-mb and rejects invalid values', () async {
      final RequestTarget cleanTarget = target('single_req_rss')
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
      final RequestTarget cleanTarget = target('rss_env_target')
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

  group('--analysis-fine-dependencies does nothing (#1718):', () {
    const old = '--analysis-fine-dependencies';
    AnalysisCache start(String dir, [List<String> flags = const []]) =>
        takeAnalysisCacheFlags([
          ...flags,
          '--analysis-session-min-files=1',
          '--analysis-store-min-inputs=0',
          '--analysis-cache-dir=$dir',
        ])!;
    Future<void> stop(AnalysisCache cache) async {
      await cache.store.disk!.flush();
      await cache.clear();
    }

    // `r` has a value while the initializer names `K`, and none once it names
    // `N`. Each user reports two equal keys only while it has one.
    Map<String, String> constant({required bool valid}) => {
      'b.dart':
          'class I {}\n'
          'class K implements I {}\n'
          'class N {}\n'
          'class Base {\n'
          '  final Object i = const <${valid ? 'K' : 'N'}>[] as List<I>;\n'
          '  const Base();\n'
          '}\n',
      'r.dart': "import 'b.dart';\nconst Object r = Base();\n",
    };
    Map<String, String> users(String import) => {
      for (var i = 0; i < 3; i++)
        'u$i.dart': "import '$import';\nconst Object u$i = {r: 1, r: 2};\n",
    };

    for (final inDependency in [false, true]) {
      test('a warm worker follows the initializer of a field, '
          '${inDependency ? 'in a dependency' : 'in the package'}', () async {
        final id = 'ignored_$inDependency';
        final dep = Directory(p.join(tmp.path, '${id}_dep'))
          ..createSync(recursive: true);
        final RequestTarget t = target(id);
        if (inDependency) {
          t
            ..files.addAll(users('package:dep/r.dart'))
            ..summaries.add(p.join(dep.path, 'dep.sum'))
            ..digests.add(p.join(dep.path, 'dep.digest'));
        } else {
          t.files.addAll(users('r.dart'));
        }
        Future<void> edit({required bool valid}) async {
          final Map<String, String> libraries = constant(valid: valid);
          if (inDependency) {
            await summarizeLibraries(dep, libraries);
          } else {
            t.files.addAll(libraries);
          }
        }

        final AnalysisCache cache = start(p.join(tmp.path, '${id}_disk'), [
          old,
        ]);
        for (final valid in [true, false, true, false]) {
          await edit(valid: valid);
          final RequestRun answer = await runBoth(t, cache);
          expect(
            'equal_keys_in_const_map'.allMatches(answer.printed),
            hasLength(valid ? 3 : 0),
            reason: answer.printed,
          );
        }
        await stop(cache);
      });
    }

    test(
      'a worker reads no entry of the store that was found with it',
      () async {
        final RequestTarget t = target('ignored_store')
          ..files.addAll({...constant(valid: true), ...users('r.dart')});
        Future<int> putsAfter(List<String> flags) async {
          final String dir = p.join(tmp.path, 'store_${flags.length}');
          final AnalysisCache before = start(dir, flags);
          await runBoth(t, before);
          await stop(before);
          final AnalysisCache cache = start(dir, [old]);
          final RequestRun answer = await runBoth(t, cache);
          await stop(cache);
          return timingCount(answer.timing, 'puts');
        }

        expect(
          await putsAfter([]),
          0,
          reason: 'one without the flag wrote them',
        );
        expect(
          await putsAfter(['--experimental-analysis-fine-dependencies']),
          greaterThan(0),
        );
      },
    );

    test('a worker accepts it and says so once, in its log', () async {
      final ({List<String> args, Map<String, Uint8List> digests}) r = (target(
        'ignored_worker',
      )..files.addAll(chain('i', 2))).write();
      final log = <String>[];
      final output = StreamController<List<int>>();
      final sink = IOSink(output.sink);
      final Future<List<Uint8List>> answers = WorkerFrames(output.stream)
          .toList();
      await IOOverrides.runZoned(
        () => runPersistentWorker(
          ['--persistent_worker', old, old],
          input: Stream.fromIterable([
            for (final id in [1, 2]) _encodeWorkRequest(id, r.args, r.digests),
          ]),
          output: sink,
          sessionTempDir: tmp.path,
          idleTrimDelay: Duration.zero,
        ),
        stderr: () => _Log(log),
      );
      await sink.close();
      await output.close();
      expect(
        (await answers).map(_decodeWorkResponse),
        everyElement((exitCode: 0, output: '')),
      );
      expect(await answers, hasLength(2));
      expect(log, [contains('$old has no effect')]);
    });
  });

  group('fine-grained dependencies, changes several libraries away', () {
    const steps = [
      'first',
      'edit',
      'again',
      'new worker',
      'undone',
      'edit2',
      'undone, new worker',
      'edit3',
    ];
    const useDep =
        "import 'package:dep/d.dart';\n"
        'Future<void> f() async {\n'
        '  int x = await a();\n'
        '  g(x);\n'
        '}\n'
        'void g(Object x) {}\n';
    String fut(String type) => 'abstract class C implements Future<$type> {}\n';

    Future<void> runSteps(
      String id,
      Future<RequestTarget> Function(String step) prepare,
    ) async {
      final String diskDir = p.join(tmp.path, 'chain_$id');
      AnalysisCache make() => AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: true,
        disk: DiskTier(diskDir, maxBytes: 64 << 20),
      );
      slotInstanceForTesting = 0;
      AnalysisCache cache = make();
      Map<String, String>? dirs;
      try {
        for (final step in steps) {
          if (step.endsWith('new worker')) {
            await cache.store.disk?.flush();
            dirs = cache.sessions!.dirsForTesting;
            await cache.clear();
            cache = make();
          }
          final RequestTarget t = await prepare(step);
          printOnFailure('step $step');
          await runBoth(t, cache);
          // Elsewhere it would find nothing, and be right without a check.
          if (dirs != null) expect(cache.sessions!.dirsForTesting, dirs);
        }
      } finally {
        slotInstanceForTesting = null;
        await cache.store.disk?.flush();
        await cache.clear();
      }
    }

    test('a new worker finds all that an earlier one stored', () async {
      final RequestTarget t = target('chain_found')
        ..files.addAll(chain('d', 10));
      AnalysisCache make() => AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: true,
        disk: DiskTier(p.join(tmp.path, 'chain_found'), maxBytes: 64 << 20),
      );
      slotInstanceForTesting = 0;
      addTearDown(() => slotInstanceForTesting = null);
      final AnalysisCache first = make();
      final RequestRun was = await run(t, cache: first);
      await first.store.disk!.flush();
      await first.clear();
      final AnalysisCache second = make();
      final RequestRun now = await run(t, cache: second);
      await second.clear();
      expect(now.printed, was.printed);
      expect(now.timing, contains(' misses=1 '));
    });

    Future<void> checkDep(
      String id, {
      required Map<String, String> before,
      required Map<String, String> change,
      required Map<String, String> users,
    }) async {
      final dep = Directory(p.join(tmp.path, 'chain_dep_$id'))
        ..createSync(recursive: true);
      final RequestTarget t = target('chain_u_$id')
        ..files.addAll(severalUsers(users))
        ..summaries.add(p.join(dep.path, 'dep.sum'))
        ..digests.add(p.join(dep.path, 'dep.digest'));
      await runSteps(id, (step) async {
        final bool edited = step != 'first' && !step.startsWith('undone');
        await summarizeLibraries(dep, {...before, if (edited) ...change});
        return t;
      });
    }

    Future<void> checkOwn(
      String id, {
      required Map<String, String> before,
      required Map<String, String> change,
    }) async {
      final RequestTarget t = target('chain_o_$id');
      await runSteps(id, (step) async {
        final bool edited = step != 'first' && !step.startsWith('undone');
        t.files.addAll({...before, if (edited) ...change});
        return t;
      });
    }

    test('follows a supertype change in a dependency summary in both file '
        'orders', () async {
      await checkDep(
        'asc',
        before: {
          'd.dart': "import 'e.dart';\nB a() => throw 1;\n",
          'e.dart': "import 'f.dart';\nabstract class B implements C {}\n",
          'f.dart': fut('int'),
        },
        change: {'f.dart': fut('String')},
        users: {'m.dart': useDep},
      );
      await checkDep(
        'desc',
        before: {
          'z.dart': "import 'y.dart';\nB a() => throw 1;\n",
          'y.dart': "import 'x.dart';\nabstract class B implements C {}\n",
          'x.dart': fut('int'),
        },
        change: {'x.dart': fut('String')},
        users: {'m.dart': useDep.replaceAll('d.dart', 'z.dart')},
      );
    }, timeout: longTest);

    // Each has the texts of k.dart and b.dart before and after.
    const kIsI = "import 'i.dart';\nclass K implements I {}\n";
    const kAlone = 'class K {}\n';
    const field =
        "import 'i.dart';\nimport 'k.dart';\nclass Base {\n"
        '  final Object i = const <K>[] as List<I>;\n  const Base();\n}\n';
    // Neither is a list of I, which the first of them reports.
    String twoFields(List<String> fields) =>
        "import 'i.dart';\nimport 'k.dart';\nclass Base {\n"
        '${fields.join()}  const Base();\n}\n';
    const cast = '  final Object a = const <K>[] as List<I>;\n';
    const typed = '  final List<I> b = const <K>[] as dynamic;\n';
    const constructor =
        "import 'i.dart';\nimport 'k.dart';\nclass Base {\n  final Object i;\n"
        '  const Base() : i = const <K>[] as List<I>;\n}\n';
    String generic(String of) => of.replaceFirst('class Base', 'class Base<T>');
    const noField = 'class Base {\n  const Base();\n}\n';
    for (final (String what, List<String> before, List<String> after) in [
      ('a type a field names', [kIsI, field], [kAlone, field]),
      ('a type a field names, and back', [kAlone, field], [kIsI, field]),
      (
        'an initializer of a field',
        [kAlone, field],
        [kAlone, field.replaceFirst('const <K>', 'const <I>')],
      ),
      (
        'an initializer of a field of a generic class',
        [kAlone, generic(field)],
        [kAlone, generic(field).replaceFirst('const <K>', 'const <I>')],
      ),
      (
        'an initializer in the constructor of a generic class',
        [kAlone, generic(constructor)],
        [kAlone, generic(constructor).replaceFirst('const <K>', 'const <I>')],
      ),
      (
        'an initializer in the constructor',
        [kAlone, constructor],
        [kAlone, constructor.replaceFirst('const <K>', 'const <I>')],
      ),
      (
        'the order of the fields',
        [
          kAlone,
          twoFields([cast, typed]),
        ],
        [
          kAlone,
          twoFields([typed, cast]),
        ],
      ),
      ('a field that is gone', [kAlone, field], [kAlone, noField]),
      ('a field that is new', [kAlone, noField], [kAlone, field]),
    ]) {
      final String id = what.replaceAll(RegExp(r'\W+'), '_');
      // The constant of App has a library of its own: its ID is new whenever its
      // manifest is built, and would have the others checked with it.
      Map<String, String> made(List<String> texts) => {
        'i.dart': 'abstract class I {}\n',
        'k.dart': texts[0],
        'b.dart': texts[1],
        'sub.dart':
            "import 'b.dart';\nclass Sub extends Base {\n  const Sub();\n}\n",
        'app.dart': "import 'b.dart';\nmixin M {}\nclass App = Base with M;\n",
        'r.dart': "import 'b.dart';\nconst Object r = Base();\n",
        's.dart': "import 'sub.dart';\nconst Object s = Sub();\n",
        'a.dart': "import 'app.dart';\nconst Object a = App();\n",
      };
      Map<String, String> users(String dep) => {
        for (final name in ['r', 's', 'a'])
          'm_$name.dart':
              "import '$dep$name.dart';\nconst z = {$name: 1, $name: 2};\n",
      };

      test(
        "follows what a dependency's constant is made from: $what",
        () async {
          await checkDep(
            'made_$id',
            before: made(before),
            change: made(after),
            users: users('package:dep/'),
          );
        },
        timeout: longTest,
      );

      test(
        'follows what a constant in own files is made from: $what',
        () async {
          await checkOwn(
            'made_$id',
            before: {...severalUsers(users('')), ...made(before)},
            change: made(after),
          );
        },
        timeout: longTest,
      );
    }

    // The constant is `r` of r.dart, in each a value before and an error after.
    const impl =
        "import 'f.dart';\nimport 'k.dart';\nclass Impl<T> implements F {\n"
        '  final Object o;\n'
        '  const Impl([Object p = const <K>[]]) : o = p as List<T>;\n}\n';
    const ofK =
        "import 'g.dart';\nimport 'k.dart';\nabstract class F {\n"
        '  const factory F() = Impl<K>;\n}\n';
    const old = "import 'k.dart';\nconst Object c = K() == K();\n";
    const two =
        "import 'g.dart';\nimport 'k.dart';\nconst Object c = Two(<K>[]);\n";
    for (final (
          String what,
          Map<String, String> before,
          Map<String, String> after,
        )
        in [
          (
            'the type argument a factory redirects with',
            {
              'i.dart': 'class I {}\n',
              'k.dart': kAlone,
              'g.dart': impl,
              'f.dart': ofK,
              'r.dart': "import 'f.dart';\nconst Object r = F();\n",
            },
            {
              'f.dart': ofK
                  .replaceFirst("'k.dart'", "'i.dart'")
                  .replaceFirst('<K>', '<I>'),
            },
          ),
          (
            'the supertype of a type a factory redirects with',
            {
              'i.dart': 'class I {}\n',
              'k.dart': kIsI,
              'g.dart':
                  "import 'f.dart';\nclass Impl<T> implements F {\n"
                  '  const Impl();\n}\n',
              'f.dart': ofK,
              'd.dart': "import 'f.dart';\nconst dynamic d = F();\n",
              'r.dart':
                  "import 'd.dart';\nimport 'g.dart';\nimport 'i.dart';\n"
                  'const Object r = d as Impl<I>;\n',
            },
            {'k.dart': kAlone},
          ),
          (
            'the language version of its library',
            {
              'k.dart': 'class K {\n  const K();\n}\n',
              'c.dart': '// @dart=3.10\n$old',
              'r.dart': "import 'c.dart';\nconst Object r = c;\n",
            },
            {'c.dart': '// @dart=2.19\n$old'},
          ),
          (
            'the language version its type arguments are inferred with',
            {
              'k.dart': kAlone,
              'g.dart': 'class Two<X extends Iterable<Y>, Y> {\n  const Two(X x);\n}\n',
              'c.dart': '// @dart=3.7\n$two',
              'r.dart':
                  "import 'c.dart';\nimport 'g.dart';\nimport 'k.dart';\n"
                  'const Object r = c as Two<List<K>, K>;\n',
            },
            {'c.dart': '// @dart=3.6\n$two'},
          ),
        ]) {
      final String id = what.replaceAll(RegExp(r'\W+'), '_');
      Map<String, String> users(String dep) => {
        'm_r.dart': "import '${dep}r.dart';\nconst z = {r: 1, r: 2};\n",
      };
      for (final (String way, Map<String, String> from, Map<String, String> to)
          in [
            ('', before, after),
            (
              ', and back',
              {...before, ...after},
              {for (final String name in after.keys) name: before[name]!},
            ),
          ]) {
        final name = '${way.isEmpty ? '' : 'back_'}$id';
        test(
          "follows what a dependency's constant is made from: $what$way",
          () async {
            await checkDep(
              'made_$name',
              before: from,
              change: to,
              users: users('package:dep/'),
            );
          },
          timeout: longTest,
        );

        test(
          'follows what a constant in own files is made from: $what$way',
          () async {
            await checkOwn(
              'made_$name',
              before: {...severalUsers(users('')), ...from},
              change: to,
            );
          },
          timeout: longTest,
        );
      }
    }

    test('follows a supertype change in own files with and without an import '
        'cycle', () async {
      await checkOwn(
        'nocycle',
        before: {
          'd.dart': "import 'e.dart';\nB a() => throw 1;\n",
          'e.dart': "import 'f.dart';\nabstract class B implements C {}\n",
          'f.dart': fut('int'),
          'm.dart': useDep.replaceAll('package:dep/', ''),
        },
        change: {'f.dart': fut('String')},
      );
      await checkOwn(
        'cycle_asc',
        before: {
          'd.dart': "import 'e.dart';\nB a() => throw 1;\n",
          'e.dart': "import 'f.dart';\nabstract class B implements C {}\n",
          'f.dart':
              "import 'd.dart';\n"
              '// ignore: unused_element\n'
              'void _u() => a();\n'
              '${fut('int')}',
          'm.dart': useDep.replaceAll('package:dep/', ''),
        },
        change: {
          'f.dart':
              "import 'd.dart';\n"
              '// ignore: unused_element\n'
              'void _u() => a();\n'
              '${fut('String')}',
        },
      );
      await checkOwn(
        'cycle_desc',
        before: {
          'z.dart': "import 'y.dart';\nB a() => throw 1;\n",
          'y.dart': "import 'x.dart';\nabstract class B implements C {}\n",
          'x.dart':
              "import 'z.dart';\n"
              '// ignore: unused_element\n'
              'void _u() => a();\n'
              '${fut('int')}',
          'zz.dart': useDep.replaceAll('package:dep/d.dart', 'z.dart'),
        },
        change: {
          'x.dart':
              "import 'z.dart';\n"
              '// ignore: unused_element\n'
              'void _u() => a();\n'
              '${fut('String')}',
        },
      );
    });

    const a = "import 'b.dart'; A a() => throw 1; typedef A = B;\n";
    const b = "import 'c.dart'; abstract class B implements Cc {}\n";
    const shapes = <(String, String, String, String)>[
      (
        'await_assigned',
        'abstract class Cc implements Future<int> {}\n',
        'abstract class Cc implements Future<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'Future<void> main() async { int x = await a(); print(x); }\n',
      ),
      (
        'await_assigned_reverse',
        'abstract class Cc implements Future<String> {}\n',
        'abstract class Cc implements Future<int> {}\n',
        "import 'package:dep/a.dart';\n"
            'Future<void> main() async { int x = await a(); print(x); }\n',
      ),
      (
        'no_longer_future',
        'abstract class Cc implements Future<int> {}\n',
        'abstract class Cc {}\n',
        "import 'package:dep/a.dart';\n"
            'Future<void> main() async { int x = await a(); print(x); }\n',
      ),
      (
        'becomes_future',
        'abstract class Cc {}\n',
        'abstract class Cc implements Future<int> {}\n',
        "import 'package:dep/a.dart';\nvoid main() { a(); }\n",
      ),
      (
        'becomes_future_async',
        'abstract class Cc {}\n',
        'abstract class Cc implements Future<int> {}\n',
        "import 'package:dep/a.dart';\n"
            'Future<void> main() async { a(); }\n',
      ),
      (
        'return_in_async',
        'abstract class Cc implements Future<int> {}\n',
        'abstract class Cc implements Future<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'Future<int> f() async => a();\nvoid main() { f(); }\n',
      ),
      (
        'assigned_to_future',
        'abstract class Cc implements Future<int> {}\n',
        'abstract class Cc implements Future<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'void main() { Future<int> x = a(); print(x); }\n',
      ),
      (
        'for_in',
        'abstract class Cc implements Iterable<int> {}\n',
        'abstract class Cc implements Iterable<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'void main() { for (int x in a()) { print(x); } }\n',
      ),
      (
        'spread_list',
        'abstract class Cc implements Iterable<int> {}\n',
        'abstract class Cc implements Iterable<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'void main() { List<int> x = [...a()]; print(x); }\n',
      ),
      (
        'spread_map',
        'abstract class Cc implements Map<int, int> {}\n',
        'abstract class Cc implements Map<int, String> {}\n',
        "import 'package:dep/a.dart';\n"
            'void main() { Map<int, int> x = {...a()}; print(x); }\n',
      ),
      (
        'await_for',
        'abstract class Cc implements Stream<int> {}\n',
        'abstract class Cc implements Stream<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'Future<void> main() async { await for (int x in a()) { print(x); } }\n',
      ),
      (
        'yield_star',
        'abstract class Cc implements Iterable<int> {}\n',
        'abstract class Cc implements Iterable<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'Iterable<int> f() sync* { yield* a(); }\nvoid main() { print(f()); }\n',
      ),
      (
        'throw_exception',
        'abstract class Cc implements Exception {}\n',
        'abstract class Cc {}\n',
        "import 'package:dep/a.dart';\nvoid main() { throw a(); }\n",
      ),
      (
        'comparable_assignment',
        'abstract class Cc implements Comparable<int> {}\n',
        'abstract class Cc implements Comparable<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'void main() { Comparable<int> x = a(); print(x); }\n',
      ),
      (
        'generic_inferred',
        'abstract class Cc implements List<int> {}\n',
        'abstract class Cc implements List<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'T f<T>(List<T> l) => l.first;\n'
            'void main() { int x = f(a()); print(x); }\n',
      ),
      (
        'future_wait',
        'abstract class Cc implements Future<int> {}\n',
        'abstract class Cc implements Future<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'Future<void> main() async { List<int> x = await Future.wait([a()]); print(x); }\n',
      ),
      (
        'future_then',
        'abstract class Cc implements Future<int> {}\n',
        'abstract class Cc implements Future<String> {}\n',
        "import 'package:dep/a.dart';\n"
            'void main() { a().then((int x) => print(x)); }\n',
      ),
      (
        'future_or',
        'abstract class Cc implements Future<int> {}\n',
        'abstract class Cc implements Future<String> {}\n',
        "import 'dart:async';\nimport 'package:dep/a.dart';\n"
            'void main() { FutureOr<int> x = a(); print(x); }\n',
      ),
    ];
    for (final (name, beforeC, afterC, user) in shapes) {
      test(
        'follows a supertype change in a dependency summary, shape $name',
        () async {
          await checkDep(
            name,
            before: {'a.dart': a, 'b.dart': b, 'c.dart': beforeC},
            change: {'c.dart': afterC},
            users: {'m.dart': user},
          );
        },
        timeout: longTest,
      );
    }

    test('follows an edit that closes, opens or widens a loop of '
        'inheritance', () async {
      const member = '{\n  @override\n  int m() => 1;\n}';
      // What three files that import each other declare, with the loop open
      // and closed.
      const loops = <String, (List<String>, List<String>)>{
        'two': (
          ['class A extends B {}', 'class B {}', ''],
          ['class A extends B {}', 'class B extends A {}', ''],
        ),
        'back': (
          ['class A {}', 'class B extends A {}', ''],
          ['class A extends B {}', 'class B extends A {}', ''],
        ),
        'three': (
          ['class A extends B {}', 'class B extends C {}', 'class C {}'],
          [
            'class A extends B {}',
            'class B extends C {}',
            'class C extends A {}',
          ],
        ),
        'implements': (
          [
            'class A implements B $member',
            'class B implements C $member',
            'class C {\n  int m() => 1;\n}',
          ],
          [
            'class A implements B $member',
            'class B implements C $member',
            'class C implements A {\n  int m() => 1;\n}',
          ],
        ),
        'mixins': (
          ['mixin A on B {}', 'mixin B on C {}', 'mixin C {}'],
          ['mixin A on B {}', 'mixin B on C {}', 'mixin C on A {}'],
        ),
        'extension_types': (
          [
            'extension type A(int i) implements B {}',
            'extension type B(int i) {}',
            '',
          ],
          [
            'extension type A(int i) implements B {}',
            'extension type B(int i) implements A {}',
            '',
          ],
        ),
        'alias': (
          ['class A extends B {}', 'typedef B = C;', 'class C {}'],
          ['class A extends B {}', 'typedef B = C;', 'class C extends A {}'],
        ),
        'private': (
          ['class A extends _A {}\nclass _A extends B {}', 'class B {}', ''],
          [
            'class A extends _A {}\nclass _A extends B {}',
            'class B extends A {}',
            '',
          ],
        ),
        // From a loop of two to one of three.
        'wider': (
          [
            'class A extends B {}',
            'class B extends A implements C {}',
            'class C {}',
          ],
          [
            'class A extends B {}',
            'class B extends A implements C {}',
            'class C extends A {}',
          ],
        ),
        'below': (
          ['class A {}', 'class B {}', 'class C extends B $member'],
          [
            'class A extends B {}',
            'class B extends A {}',
            'class C extends B $member',
          ],
        ),
      };
      Map<String, String> files({required bool closed}) => {
        for (final MapEntry(key: id, value: (opened, looped)) in loops.entries)
          for (final (int i, String text) in (closed ? looped : opened).indexed)
            '${id}_$i.dart': [
              // The package's language version has no extension types.
              if (id == 'extension_types') '// @dart=3.3',
              for (var other = 0; other < 3; other++)
                if (other != i) "import '${id}_$other.dart';",
              '$text\n',
            ].join('\n'),
      };
      final Map<String, String> opened = files(closed: false);
      final Map<String, String> closed = files(closed: true);
      await checkOwn('loop_closed', before: opened, change: closed);
      await checkOwn('loop_opened', before: closed, change: opened);
    }, timeout: longTest);

    test(
      'follows an edit of a type alias that refers to itself, or did',
      () async {
        const use = "import 'a.dart';\nint use(A a) => a;\n";
        const looped = {
          'a.dart': "import 'b.dart';\ntypedef A = B Function();\n",
          'b.dart': "import 'a.dart';\ntypedef B = A;\n",
        };
        final opened = {
          ...looped,
          'b.dart': "import 'a.dart';\ntypedef B = int;\n",
        };
        final Map<String, String> commented = {
          for (final MapEntry(:key, :value) in looped.entries)
            key: '// A comment.\n$value',
        };
        await checkOwn(
          'alias_comment',
          before: {...looped, 'u.dart': use},
          change: commented,
        );
        await checkOwn(
          'alias_user',
          before: {...looped, 'u.dart': use},
          change: {'u.dart': '// Edited.\n$use'},
        );
        await checkOwn(
          'alias_closed',
          before: {...opened, 'u.dart': use},
          change: looped,
        );
        await checkOwn(
          'alias_opened',
          before: {...looped, 'u.dart': use},
          change: opened,
        );
      },
      timeout: longTest,
    );

    test('follows an import that becomes deferred, and one that stops '
        'being', () async {
      const u =
          'const y = 1;\nclass U {\n  const U();\n  static const s = 1;\n}\n';
      const twice = 'const m = {v: 1, v: 2};';
      const equal = 'const m = {v: 1, 1: 2};';
      // What a library with the import declares, and a user of it.
      const uses = <String, (String, String)>{
        'constant': ('const Object v = p.y;', equal),
        'constant_of_one': (
          'const Object w = p.y;\nconst Object v = w;',
          equal,
        ),
        'static_field': ('const Object v = p.U.s;', equal),
        'creation': ('const Object v = p.U();', twice),
        'type': ('const Object v = p.U;', twice),
        'type_argument': ('const Object v = <p.U>[];', twice),
        'default_value': (
          'class C {\n  const C([this.o = p.y]);\n  final Object o;\n}',
          'const Object m = C();',
        ),
        'super_parameter': (
          'class C {\n  const C([this.o = p.y]);\n  final Object o;\n}',
          'class D extends C {\n  const D([super.o]);\n}\nconst Object m = D();',
        ),
        'initializer': (
          'class C {\n  const C() : o = p.y;\n  final Object o;\n}',
          'const Object m = C();',
        ),
        'field': (
          'class C {\n  const C();\n  final Object o = p.y;\n}',
          'const Object m = C();',
        ),
        'static_constant': (
          'class C {\n  static const Object v = p.y;\n}',
          'const m = {C.v: 1, 1: 2};',
        ),
        'enum_argument': (
          'enum C {\n  x(p.y);\n\n  const C(this.o);\n  final Object o;\n}',
          'const Object m = C.x;',
        ),
      };
      Map<String, String> declared({required bool deferred}) => {
        'u.dart': u,
        for (final MapEntry(key: id, value: (text, _)) in uses.entries)
          'c_$id.dart':
              "import 'u.dart' ${deferred ? 'deferred ' : ''}as p;\n$text\n",
      };
      Map<String, String> users(String from) => {
        for (final MapEntry(key: id, value: (_, text)) in uses.entries) ...{
          'a_$id.dart': "import '${from}c_$id.dart';\n$text\n",
          'b_$id.dart': "import 'a_$id.dart';\nconst Object b = m;\n",
        },
      };
      for (final deferred in [true, false]) {
        final Map<String, String> before = declared(deferred: !deferred);
        final Map<String, String> change = declared(deferred: deferred);
        await checkOwn(
          'own_deferred_$deferred',
          before: {...before, ...users('')},
          change: change,
        );
        await checkDep(
          'dep_deferred_$deferred',
          before: before,
          change: change,
          users: users('package:dep/'),
        );
      }
    }, timeout: longTest);

    test('gives an error in a constant of a summary the same place each '
        'time', () async {
      const classes = {
        'field': 'final Object o = p.y;\n  const C();',
        'redirect':
            'final Object o;\n  const C.a(this.o);\n  const C() : this.a(p.y);',
        'type': "final int o = 'x' as dynamic;\n  const C();",
      };
      final dep = Directory(p.join(tmp.path, 'dep_place'))..createSync();
      await summarizeLibraries(dep, {
        'u.dart': 'const y = 1;\n',
        for (final MapEntry(key: id, value: members) in classes.entries)
          '$id.dart':
              "import 'u.dart' deferred as p;\nclass C {\n  $members\n}\n",
      });
      final RequestTarget t = target('place')
        ..files.addAll({
          for (final id in classes.keys)
            'a_$id.dart': "import 'package:dep/$id.dart';\n\nconst m = C();\n",
        })
        ..summaries.add(p.join(dep.path, 'dep.sum'))
        ..digests.add(p.join(dep.path, 'dep.digest'));
      // The summary has no offsets.
      final String printed = (await run(t)).printed;
      expect(
        RegExp(r'a_\w+\.dart:\S+').allMatches(printed).map((e) => e[0]).toSet(),
        {for (final id in classes.keys) 'a_$id.dart:1:1'},
      );
      await runSteps('place', (step) async => t);
    }, timeout: longTest);

    // The analyzer (14.5.0) writes such a name to a summary, reads it back as
    // null and throws.
    test('a call of a name that two imports of a dependency declare, or an '
        'await, is no error of its users (#1738)', () async {
      const constants = {
        'variable': 'const Object c = X(1);\n',
        'function': 'const Object c = [f()];\n',
        'field':
            'class C {\n  final Object o = X(1);\n  const C();\n}\n'
            'const Object c = C();\n',
        'initializer':
            'class C {\n  final Object o;\n  const C() : o = X(1);\n}\n'
            'const Object c = C();\n',
        'default_value':
            'class C {\n  final Object o;\n  const C([this.o = const X(1)]);\n}\n'
            'const Object c = C();\n',
        'annotation':
            'class C {\n  const C(Object o);\n}\n'
            '@C(X(1))\nconst Object c = 1;\n',
        'awaited':
            'class C {\n  const C() : assert(await f() == 1);\n}\n'
            'const Object c = C();\n',
      };
      const declared =
          'class X {\n  const X(int i);\n}\n'
          'int f() => 1;\n';
      final dep = Directory(p.join(tmp.path, 'dep_ambiguous'))..createSync();
      await summarizeLibraries(dep, {
        'a.dart': declared,
        'b.dart': declared,
        for (final MapEntry(:key, :value) in constants.entries)
          '$key.dart': "import 'a.dart';\nimport 'b.dart';\n$value",
      });
      for (final uses in [true, false]) {
        final RequestTarget t = target('ambiguous_$uses')
          ..files.addAll({
            for (final id in constants.keys)
              'u_$id.dart': uses
                  ? "import 'package:dep/$id.dart';\n\n"
                        'const Object d = [c];\nfinal Object e = c;\n'
                  : "export 'package:dep/$id.dart';\n",
          })
          ..summaries.add(p.join(dep.path, 'dep.sum'))
          ..digests.add(p.join(dep.path, 'dep.digest'));
        final RequestRun fresh = await run(t);
        expect(fresh.code, 0, reason: fresh.printed);
        expect(fresh.printed, isEmpty);
        await runSteps('ambiguous_$uses', (step) async => t);
      }
    }, timeout: longTest);

    test('the package that calls an ambiguous name is told of it, whatever its '
        'summary leaves out', () async {
      const declared = 'class X {\n  const X(int i);\n}\n';
      const calls =
          "import 'a.dart';\nimport 'b.dart';\n\n"
          'class C {\n  const C(Object o);\n}\n\n'
          '@C(X(1))\nconst Object c = X(2);\n';
      const files = {'a.dart': declared, 'b.dart': declared, 'c.dart': calls};
      final dep = Directory(p.join(tmp.path, 'dep_told'))..createSync();
      await summarizeLibraries(dep, files);
      final RequestTarget t = target('told')..files.addAll(files);
      await runSteps('told', (step) async {
        final RequestRun fresh = await run(t);
        expect(fresh.code, 1);
        for (final place in ['c.dart:8:4', 'c.dart:9:18']) {
          expect(
            fresh.printed,
            matches('${RegExp.escape(place)}.*ambiguous_import'),
          );
        }
        return t;
      });
    }, timeout: longTest);

    test('a summary holds every call of an ambiguous name and every await so '
        'that it can be read back', () async {
      const text = '''
@A(X(1))
library;

@A(X(2))
import 'a.dart';
import 'b.dart';
@A(X(3))
export 'dart:async' show Timer;
@A(X(4))
part 'p.dart';

class A {
  const A(Object o);
}

@A(X(5))
typedef T<@A(X(6)) S> = List<S>;

@A(X(7))
extension E<@A(X(8)) S> on int {
  @A(X(9))
  int m<@A(X(10)) U>(@A(X(11)) int i, [Object o = const X(12)]) => 1;
}

@A(X(13))
enum N {
  @A(X(14))
  a(X(15));

  @A(X(16))
  const N(Object o);
}

@A(X(17))
mixin M<@A(X(18)) S> {
  @A(X(19))
  int get g => 1;
  @A(X(20))
  set g(@A(X(21)) int v) {}
}

@A(X(22))
class C<@A(X(23)) S> extends A {
  @A(X(24))
  final Object o = X(25);
  final Object q;
  static const Object s = [X(26)];

  @A(X(27))
  const C([Object p = await X(28), Object r = const X(46)])
    : q = [await X(29), await await X(47)],
      assert(await X(30) == 1),
      super(await X(31));
  const C.redirects() : this(X(32));
}

@A(X(33))
extension type const Y(@A(X(34)) int i) {}

@A(X(35))
int f<@A(X(36)) S>(@A(X(37)) int i, {Object o = const X(38)}) => 1;

@A(await X(39))
const Object v = {1: A(await X(40)), 2: await X(48)};

@A(await X(49))
const Object j = 1, k = X(50);

@A(X(41))
int get h => 1;

@A(X(42))
set h(@A(X(43)) int i) {}
''';
      const declared = 'class X {\n  const X(int i);\n}\n';
      final dep = Directory(p.join(tmp.path, 'dep_ambiguous_all'))
        ..createSync();
      await summarizeLibraries(dep, {
        'a.dart': declared,
        'b.dart': declared,
        'c.dart': text,
        'p.dart':
            "part of 'c.dart';\n\n@A(X(44))\nconst Object w = await X(45);\n",
      });
      final collection = AnalysisContextCollectionImpl(
        includedPaths: [p.normalize(dep.absolute.path)],
        sdkPath: p.normalize(sdkDir.absolute.path),
        sdkSummaryPath: p.normalize(sdkSummary.absolute.path),
        librarySummaryPaths: [p.normalize(p.join(dep.path, 'dep.sum'))],
      );
      final read = <String>[];
      void annotations(Metadata metadata) => read.addAll([
        for (final ElementAnnotation annotation in metadata.annotations)
          annotation.toSource(),
      ]);
      void visit(FragmentImpl fragment) {
        annotations(fragment.metadata);
        if (fragment case final VariableFragmentImpl variable) {
          read.add('${variable.constantInitializer2?.toSource()}');
        }
        if (fragment case final ConstructorFragmentImpl constructor) {
          read.addAll([
            for (final ConstructorInitializer initializer
                in constructor.constantInitializers)
              initializer.toSource(),
          ]);
        }
        fragment.children.forEach(visit);
        if (fragment case final TypeAliasFragmentImpl alias) {
          alias.typeParameters.forEach(visit);
        }
      }

      try {
        final SomeLibraryElementResult result = await collection
            .contexts
            .single
            .driver
            .getLibraryByUri('package:dep/c.dart');
        final library =
            (result as LibraryElementResult).element as LibraryElementImpl;
        annotations(library.metadata);
        for (final LibraryFragmentImpl unit in library.fragments) {
          for (final LibraryImportImpl import in unit.libraryImports) {
            annotations(import.metadata);
          }
          for (final LibraryExportImpl export in unit.libraryExports) {
            annotations(export.metadata);
          }
          for (final PartIncludeImpl part in unit.parts) {
            annotations(part.metadata);
          }
          unit.children.forEach(visit);
        }
      } finally {
        await collection.dispose();
      }
      final List<int> found =
          RegExp(r'X\((\d+)\)')
              .allMatches(read.join('\n'))
              .map((match) => int.parse(match[1]!))
              .toSet()
              .toList()
            ..sort();
      expect(found, [for (var i = 1; i <= 50; i++) i]);
    });

    for (final fine in [false, true]) {
      test('a function type with type parameters in a constant is the same '
          'read back (fine-grained dependencies: $fine)', () async {
        const own = 'int Function<T>(T)';
        const nested = 'void Function(int Function<S>(S) g)';
        Map<String, String> library(String type) => {
          'c.dart':
              'class G<T> {\n  const G();\n}\n'
              'const Object c = G<$type>();\nconst Object n = G<$nested>();\n'
              'int f<T>(T a) => 1;\nconst int i = f is $type ? 1 : 0;\n',
        };
        // The last three are wrong, if the type is the one written.
        String user(String at) =>
            "import '${at}c.dart';\n"
            'const c1 = c as G<$own>;\nconst n1 = n as G<$nested>;\n'
            'const c2 = c as G<int>;\nconst n2 = n as G<int>;\n'
            'const i1 = 1 ~/ (i - 1);\n';
        final dep = Directory(p.join(tmp.path, 'dep_generic$fine'))
          ..createSync();
        final RequestTarget inside = target('generic_own_$fine')
          ..files['u.dart'] = user('');
        final RequestTarget outside = target('generic_user_$fine')
          ..summaries.add(p.join(dep.path, 'dep.sum'))
          ..digests.add(p.join(dep.path, 'dep.digest'))
          ..files['u.dart'] = user('package:dep/');
        final cache = AnalysisCache(
          maxBytes: 64 << 20,
          sessionMinFiles: 1,
          storeMinInputs: 0,
          fineDependencies: fine,
        );
        addTearDown(cache.clear);
        for (final (String type, Set<String> wrong) in [
          (own, {'4', '5', '6'}),
          ('String Function<T>(T)', {'2', '4', '5'}),
        ]) {
          await summarizeLibraries(dep, library(type));
          inside.files.addAll(library(type));
          for (final t in [inside, outside]) {
            for (var body = 0; body < 2; body++) {
              final RequestRun r = await runBoth(t, cache);
              final Set<String?> places = {
                for (final Match m in RegExp(
                  r'u\.dart:(\d+):',
                ).allMatches(r.printed))
                  m[1],
              };
              expect(places, wrong, reason: r.printed);
              expect(r.timing, isNot(contains('again=')));
              t.files['u.dart'] = '${t.files['u.dart']!}// An edit.\n';
            }
          }
        }
      });
    }

    for (final fine in [false, true]) {
      test('an edit of a function type with type parameters in a constant '
          'reaches who uses it through another library '
          '(fine-grained dependencies: $fine)', () async {
        Map<String, String> library(String type, String from) => {
          'a.dart': 'class A {}\n',
          'b.dart': 'class A {}\n',
          'c.dart':
              "import '$from';\nimport 'a.dart' as p;\n"
              'p.A f<T>(T a) => p.A();\nconst int i = f is $type ? 1 : 0;\n',
          'd.dart': "import 'c.dart';\nconst int k = i;\n",
        };
        const user = "import 'package:dep/d.dart';\nconst a = 1 ~/ k;\n";
        final dep = Directory(p.join(tmp.path, 'dep_edited$fine'))
          ..createSync();
        final RequestTarget t = target('edited_$fine')
          ..summaries.add(p.join(dep.path, 'dep.sum'))
          ..digests.add(p.join(dep.path, 'dep.digest'))
          ..files['u.dart'] = user;
        final cache = AnalysisCache(
          maxBytes: 64 << 20,
          sessionMinFiles: 1,
          storeMinInputs: 0,
          fineDependencies: fine,
        );
        addTearDown(cache.clear);
        for (final (String type, String from, bool wrong) in [
          ('A Function<T>(T)', 'a.dart', false),
          // The same words, but another class.
          ('A Function<T>(T)', 'b.dart', true),
          // Other words, but the same class.
          ('Object Function<T>(T)', 'a.dart', false),
          ('Function<T>(T, Object)', 'a.dart', true),
        ]) {
          await summarizeLibraries(dep, library(type, from));
          final RequestRun r = await runBoth(t, cache);
          expect(r.printed.contains('u.dart:2:'), wrong, reason: r.printed);
          expect(r.timing, isNot(contains('again=')));
        }
      });
    }

    for (final fine in [false, true]) {
      test('a new worker finds a wrong constant where it stands '
          '(fine-grained dependencies: $fine)', () async {
        // Each in a library of its own: one is enough to link it again.
        Map<String, String> texts(int body) => {
          'a.dart':
              'extension E on Object {\n  int get g => $body;\n}\n'
              'const a = E(1).g;\n',
          'b.dart':
              'extension E on Object {\n  int get g => $body;\n}\n'
              'int n = 1;\n'
              'const b = [1, E(1).g, n];\n',
          'c.dart':
              'Future<int> f() async => $body;\n'
              'const c = await f();\n',
          // Evaluates the constant of d.dart before that is checked.
          'c1.dart': "import 'd.dart';\nconst c1 = d;\nint g() => $body;\n",
          'd.dart':
              'class D {\n  final Object? o;\n  const D([this.o = D()]);\n}\n'
              'const d = D();\nint f() => $body;\n',
        };
        final RequestTarget t = target('stands_$fine');
        addTearDown(() => slotInstanceForTesting = null);
        for (var body = 1; body < 4; body++) {
          t.files.addAll(texts(body));
          slotInstanceForTesting = 0;
          final cache = AnalysisCache(
            maxBytes: 64 << 20,
            sessionMinFiles: 1,
            storeMinInputs: 0,
            fineDependencies: fine,
            disk: DiskTier(p.join(tmp.path, 'stands$fine'), maxBytes: 64 << 20),
          );
          final RequestRun r = await runBoth(t, cache);
          for (final place in [
            'a.dart:4:11',
            'b.dart:5:15',
            'c.dart:2:11',
            'd.dart:3:9',
          ]) {
            expect(r.printed, contains(place));
          }
          // Else it found nothing to read back.
          if (body > 1) expect(timingCount(r.timing, 'hits'), greaterThan(0));
          await cache.store.disk!.flush();
          await cache.clear();
        }
      });
    }

    for (final fine in [false, true]) {
      test('random constants are found the same again by a new worker '
          '(fine-grained dependencies: $fine)', () async {
        final random = Random(4);
        final List<String> places = [
          for (var i = 0; i < 40; i++)
            _constantPlaces[i % _constantPlaces.length].replaceAll(
              '#',
              _randomConstant(random),
            ),
        ];
        const twice =
            'class X {\n  final Object? o;\n  const X([this.o]);\n'
            '  static const s = 1;\n}\nint y([Object? o]) => 1;\n';
        final libraries = <String, String>{
          'a.dart': twice,
          'b.dart': twice,
          'k.dart':
              'class K {\n  final Object? o;\n  const K([this.o]);\n}\n'
              'enum V { a }\nconst n = 1;\n'
              'extension E on Object? {\n  int get g => 1;\n}\n',
          // Each in a library of its own: one is enough to link it again.
          for (final (int i, String place) in places.indexed)
            'x$i.dart':
                "import 'a.dart';\nimport 'b.dart';\nimport 'k.dart';\n"
                "import 'k.dart' as p;\n$place\n",
        };
        final dep = Directory(p.join(tmp.path, 'dep_random$fine'))
          ..createSync();
        await summarizeLibraries(dep, libraries);
        String user(String at, int i) =>
            "import '${at}x$i.dart';\n${i.isEven ? 'final' : 'const'} d = c;\n";
        final RequestTarget own = target('random_own_$fine')
          ..files.addAll(libraries);
        final RequestTarget other = target('random_user_$fine')
          ..summaries.add(p.join(dep.path, 'dep.sum'))
          ..digests.add(p.join(dep.path, 'dep.digest'));
        for (var i = 0; i < places.length; i++) {
          own.files['u$i.dart'] = user('', i);
          other.files['u$i.dart'] = user('package:dep/', i);
        }
        addTearDown(() => slotInstanceForTesting = null);
        for (var body = 1; body < 3; body++) {
          slotInstanceForTesting = 0;
          final cache = AnalysisCache(
            maxBytes: 64 << 20,
            sessionMinFiles: 1,
            storeMinInputs: 0,
            fineDependencies: fine,
            disk: DiskTier(p.join(tmp.path, 'random$fine'), maxBytes: 64 << 20),
          );
          for (final t in [own, other]) {
            // Edits each body, so that nothing is taken as it was.
            t.files.updateAll(
              (_, text) =>
                  '${text.split('int body').first}'
                  'int body() {\n  return $body;\n}\n',
            );
            final RequestRun r = await runBoth(t, cache);
            expect(r.printed, isNot(contains('analyzer failed')));
            // Nor may it have failed with the store and been right without.
            expect(r.timing, isNot(contains('again=')));
          }
          await cache.store.disk!.flush();
          await cache.clear();
        }
      }, timeout: longTest);
    }

    test('plain body edit runs no second manifest pass', () async {
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: true,
      );
      addTearDown(cache.clear);
      final RequestTarget t = target('body_cost')
        ..files.addAll({
          'd.dart': "import 'e.dart';\nB a() => throw 1;\n",
          'e.dart': "import 'f.dart';\nabstract class B implements C {}\n",
          'f.dart':
              "import 'd.dart';\n"
              '// ignore: unused_element\n'
              'void _u() => a();\n'
              'abstract class C implements Future<int> {}\n',
          'm.dart': useDep.replaceAll('package:dep/', ''),
        });
      expect((await runBoth(t, cache)).code, 0);
      manifestSecondPassRunsForTesting = 0;
      manifestMissedCountForTesting = 0;
      t.files['f.dart'] = t.files['f.dart']!.replaceFirst(
        '=> a();',
        '=> a(); // x',
      );
      expect((await runBoth(t, cache)).code, 0);
      expect(manifestSecondPassRunsForTesting, 0);
      expect(manifestMissedCountForTesting, 0);
    });

    test('summarize session follows a supertype change in an import '
        'cycle', () async {
      final dir = Directory(p.join(tmp.path, 'sum_cycle'))
        ..createSync(recursive: true);
      final srcDir = Directory(p.join(dir.path, 'src'))
        ..createSync(recursive: true);
      final stageDir = Directory(p.join(dir.path, 'stage'))
        ..createSync(recursive: true);
      final cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: true,
      );
      addTearDown(cache.clear);

      Future<int> runSum(
        Map<String, String> files, {
        required String outName,
        AnalysisCache? useCache,
      }) async {
        final sources = <String, String>{};
        for (final MapEntry(:key, :value) in files.entries) {
          final String path = p.join(srcDir.path, key);
          File(path)
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(value);
          sources[key] = path;
        }
        final String sumOut = p.join(dir.path, outName);
        final String stage = useCache == null
            ? p.join(stageDir.path, 'fresh')
            : p.join(stageDir.path, 'cached');
        final err = StringBuffer();
        final int code = await runSingleRequest(
          [
            'summarize',
            '--sdk',
            sdkDir.path,
            '--sdk-summary',
            sdkSummary.path,
            '--stage-dir',
            stage,
            '--summary-root',
            stage,
            '--packages',
            p.join(stage, 'package_config.json'),
            '--out',
            sumOut,
            for (final MapEntry(:key, :value) in sources.entries) ...[
              '--source',
              p.join(stage, 'lib', key),
              '--stage-from',
              value,
              '--uri',
              'package:cyc/$key',
            ],
            '--own-root',
            'cyc\t$stage',
            '--package-record',
            'cyc\tpkg/cyc\t3.0',
          ],
          outSink: err,
          errSink: err,
          resourceProvider: PhysicalResourceProvider.INSTANCE,
          analysisCache: useCache,
          inputDigests: {
            sdkSummary.path: Uint8List.fromList(
              sha256.convert(sdkSummary.readAsBytesSync()).bytes,
            ),
            for (final String path in sources.values)
              path: Uint8List.fromList(
                sha256.convert(File(path).readAsBytesSync()).bytes,
              ),
          },
        );
        expect(code, 0, reason: '$err');
        // Check downstream type inferred from `a()` via `analyze`.
        final RequestTarget check =
            target('sum_cycle_check_${useCache == null ? 'f' : 'c'}')
              ..files['u.dart'] =
                  "import 'package:cyc/m.dart';\nint use() => inferred;\n"
              ..summaries.add(sumOut);
        return (await run(check)).code;
      }

      Map<String, String> filesWith(String t) => {
        'd.dart': "import 'e.dart';\nB a() => throw 1;\n",
        'e.dart': "import 'f.dart';\nabstract class B implements C {}\n",
        'f.dart':
            "import 'd.dart';\n"
            '// ignore: unused_element\n'
            'void _u() => a();\n'
            'abstract class C implements Future<$t> {}\n',
        'm.dart':
            "import 'd.dart';\n"
            'T pick<T>(Future<T> f) => throw 1;\n'
            'final inferred = pick(a());\n',
      };

      final int firstCached = await runSum(
        filesWith('int'),
        outName: 'cached.sum',
        useCache: cache,
      );
      final int firstFresh = await runSum(
        filesWith('int'),
        outName: 'fresh.sum',
      );
      expect(firstCached, firstFresh);
      expect(firstCached, 0);

      final int secondCached = await runSum(
        filesWith('String'),
        outName: 'cached.sum',
        useCache: cache,
      );
      final int secondFresh = await runSum(
        filesWith('String'),
        outName: 'fresh.sum',
      );
      expect(secondCached, secondFresh);
      expect(secondCached, isNot(0));
    });
  });
}

final class _Fake implements AnalysisSession {
  _Fake(this.files);

  @override
  final int files;
  bool disposed = false;

  @override
  Future<void> dispose() async => disposed = true;
}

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

/// A worker that is asked for summaries and tells of each request.
final class _TimedWorker {
  _TimedWorker(
    String sessionTempDir, {
    List<String> flags = const [],
    int Function()? currentRssBytes,
  }) {
    _answers = StreamIterator(WorkerFrames(_output.stream));
    _done = IOOverrides.runZoned(
      () => runPersistentWorker(
        [
          '--persistent_worker',
          workerTimingFlag,
          '--analysis-store-min-inputs=0',
          '--analysis-session-min-files=1',
          ...flags,
        ],
        input: _input.stream,
        output: _sink,
        sessionTempDir: sessionTempDir,
        currentRssBytes: currentRssBytes,
        idleTrimDelay: _idleTrimDelay,
      ),
      stderr: () => _Log(printed),
    );
  }

  static const _idleTrimDelay = Duration(milliseconds: 500);

  final _input = StreamController<List<int>>();
  final _output = StreamController<List<int>>();
  late final _sink = IOSink(_output.sink);
  late final StreamIterator<Uint8List> _answers;
  late final Future<void> _done;

  /// What the worker wrote to stderr.
  final List<String> printed = [];
  int _requests = 0;

  /// Summarizes [files] of package [name], expects what a run without a worker
  /// writes, and returns the request's timing line. Without [digests] it sends
  /// none, as Bazel does for no input.
  Future<String> summarize(
    String name,
    Map<String, String> files, {
    bool digests = true,
  }) async {
    final ({List<String> args, Map<String, Uint8List> digests}) request =
        _summaryRequest(name, files);
    _input.add(
      _encodeWorkRequest(
        ++_requests,
        request.args,
        digests ? request.digests : const {},
      ),
    );
    expect(await _answers.moveNext(), isTrue);
    final ({int exitCode, String output}) answer = _decodeWorkResponse(
      _answers.current,
    );
    expect(answer.exitCode, 0, reason: answer.output);
    final String line = printed.lastWhere((line) => line.contains('total='));
    // Digests, as a matcher takes long for the bytes of a large summary.
    List<Digest> written() => [
      for (final ext in ['sum', 'digest', 'unused'])
        sha256.convert(
          File(p.join(tmp.path, name, 'out.$ext')).readAsBytesSync(),
        ),
    ];
    final List<Digest> kept = written();
    final out = StringBuffer();
    final int code = await runSingleRequest(
      request.args,
      outSink: out,
      errSink: out,
      resourceProvider: PhysicalResourceProvider.INSTANCE,
    );
    expect(code, 0, reason: '$out');
    expect(kept, written(), reason: line);
    return line;
  }

  /// Waits until the worker trimmed what it keeps.
  Future<void> idled() => Future.delayed(_idleTrimDelay * 3);

  Future<void> close() async {
    await _input.close();
    await _done;
    await _answers.cancel();
    await _sink.close();
    await _output.close();
  }
}

/// A request that summarizes [files] of package [name].
({List<String> args, Map<String, Uint8List> digests}) _summaryRequest(
  String name,
  Map<String, String> files,
) {
  final String dir = p.join(tmp.path, name);
  final String stage = p.join(dir, 'stage');
  String input(String file) => p.join(dir, 'in', file);
  for (final MapEntry(:key, :value) in files.entries) {
    File(input(key))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(value);
  }
  return (
    args: [
      'summarize',
      ...['--sdk', sdkDir.path, '--sdk-summary', sdkSummary.path],
      ...['--stage-dir', stage, '--summary-root', stage],
      ...['--packages', p.join(stage, 'package_config.json')],
      ...['--out', p.join(dir, 'out.sum')],
      ...['--digest-out', p.join(dir, 'out.digest')],
      ...['--unused-inputs-out', p.join(dir, 'out.unused')],
      for (final String file in files.keys) ...[
        ...['--source', p.join(stage, 'lib', file)],
        ...['--stage-from', input(file)],
        ...['--uri', 'package:$name/$file'],
      ],
      ...['--package-record', '$name\t\t3.10', '--own-root', '$name\t$stage'],
    ],
    digests: {
      for (final path in [sdkSummary.path, ...files.keys.map(input)])
        p.normalize(path): Uint8List.fromList(
          sha256.convert(File(path).readAsBytesSync()).bytes,
        ),
    },
  );
}

/// The lines written to it as a process's stderr.
final class _Log implements Stdout {
  _Log(this._lines);

  final List<String> _lines;

  @override
  void writeln([Object? object = '']) => _lines.add('$object');

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
    // As Bazel sends it: in hexadecimal digits.
    final Uint8List digest = utf8.encode('${Digest(e.value)}');
    final nested = WorkerWriter()
      ..varint((1 << 3) | 2)
      ..varint(pathBytes.length)
      ..raw(pathBytes)
      ..varint((2 << 3) | 2)
      ..varint(digest.length)
      ..raw(digest);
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
