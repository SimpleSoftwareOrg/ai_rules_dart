// The `analyzer_summary` worker letting go of what a lint loaded, and going on
// from its store (`LettingGo` in `library_loading.dart`): it finds what a
// worker that keeps everything finds, and what one without a store does.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:analyzer/src/dart/analysis/driver.dart' show AnalysisDriver;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analysis_session_test_support.dart';
import 'analyzer_summary.dart';
import 'api_edit_variants.dart';
import 'library_loading.dart'
    show LettingGo, letGoForTesting, mostInRestoredCycle;

void main() {
  setUpRequests(() => Directory.systemTemp.createTempSync('letting_go_test'));

  group('letting go of what was loaded', () {
    /// Runs [t] in a worker that lets go when [now] says so, in one that never
    /// does, and without a store. All find the same, and the first asks the
    /// analyzer about no file the second does not ask about, and with [exact]
    /// about the same: else the second may ask about more, as the analyzer
    /// notes more requirements of elements it has just read.
    Future<RequestRun> runLettingGo(
      RequestTarget t,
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
      final RequestRun going = await run(t, cache: caches.going);
      letGoForTesting = _never;
      askingForTesting = (path) => askedStaying.add(p.basename(path));
      final RequestRun staying = await run(t, cache: caches.staying);
      askingForTesting = null;
      final RequestRun fresh = await run(t);
      for (final other in [staying, fresh]) {
        expect(
          going.code,
          other.code,
          reason: '${going.timing}\n${going.printed}\n${other.printed}',
        );
        expect(going.printed, other.printed);
        expect(going.stamp, other.stamp);
      }
      List<String?> facts(RequestRun of) => [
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
        timeout: longTest,
        () async {
          final dep = Directory(p.join(tmp.path, 'gdep$fine'))
            ..createSync(recursive: true);
          await summarizeDep(dep, 'int answer() => 42;\n');
          final RequestTarget t = target('going$fine')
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
          final RequestRun opened = await runLettingGo(t, caches);
          expect(opened.code, 0, reason: opened.printed);
          // While loading, at the end of that, and while checking.
          expect(
            timingCount(opened.timing, 'let_go'),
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
            final RequestRun r = await runLettingGo(t, caches);
            expect(r.printed, contains(broken), reason: file);
            expect(r.timing, contains('session=hit'));
            t.files[file] = text;
            final RequestRun undone = await runLettingGo(t, caches);
            expect(undone.code, 0, reason: undone.printed);
          }

          // A member nobody uses reaches nobody but its own library.
          final String a = t.files['a.dart']!;
          t.files['a.dart'] = a.replaceFirst(
            'int m()',
            'int n() => 2;\n  int m()',
          );
          final RequestRun added = await runLettingGo(t, caches);
          expect(added.code, 0, reason: added.printed);
          if (fine) expect(timingCount(added.timing, 'affected'), lessThan(3));
          t.files['a.dart'] = a;
          await runLettingGo(t, caches);

          await summarizeDep(dep, "String answer() => '42';\n");
          final RequestRun swapped = await runLettingGo(t, caches);
          expect(swapped.printed, contains('dep_use.dart'));
          // The bundles as they are now, also after letting go of them.
          expect(swapped.timing, contains('session=swapped'));
          expect(swapped.timing, contains('let_go'));
          t.files['c.dart'] = '${t.files['c.dart']}int more() => 1;\n';
          final RequestRun after = await runLettingGo(t, caches);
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
        timeout: longTest,
        () async {
          final RequestTarget t = target('gprefix$fine')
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
              final RequestRun r = await runLettingGo(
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

          // Only the ID of a constant tells that its import was deferred. A
          // user checked while it was, in a worker that let go, is checked
          // again after that.
          t.files['named.dart'] =
              "import 'named1.dart' deferred as p;\n$_named";
          t.files['named_user.dart'] = '$_namedUser// Another.\n';
          await runLettingGo(t, caches, exact: false, lost: lost);
          t.files['named.dart'] = _prefixEditVariants['named.dart']!.first;
          letGoForTesting = _always;
          final RequestRun undone = await run(t, cache: caches.going);
          letGoForTesting = null;
          expect(undone.printed, (await run(t)).printed);
        },
      );
    }

    // In two halves, as all of them took minutes on Windows.
    for (final (bool fine, bool even) in const [
      (false, false),
      (false, true),
      (true, false),
      (true, true),
    ]) {
      test(
        'finds what a constant that is an error means elsewhere, where only '
        'that is shown (fine-grained dependencies: $fine, '
        '${even ? 'even' : 'odd'} ones)',
        timeout: longTest,
        () async {
          final name = 'gbroken$fine$even';
          final List<String> constants = [
            for (final (int i, String constant) in _brokenConstants.indexed)
              if (i.isEven == even) constant,
          ];
          final first =
              '// ignore_for_file: ${_brokenConstantCodes.join(', ')}\n';
          final RequestTarget t = target(name)
            ..files.addAll({
              'named1.dart': _prefixEditVariants['named1.dart']![0],
              'named2.dart': _prefixEditVariants['named2.dart']![0],
              for (final (int i, String constant) in constants.indexed) ...{
                'a$i.dart': '$first$constant\n',
                'b$i.dart': "import 'a$i.dart';\n$_constantUser",
              },
            });
          final DiskTier disk = _diskTier(
            p.join(tmp.path, '${name}_disk'),
            maxBytes: 256 << 20,
          );
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine, disk: disk);
          Future<void> check(String step) async {
            printOnFailure(step);
            final RequestRun r = await runLettingGo(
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
          for (var i = 0; i < constants.length; i++) {
            t.files['b$i.dart'] = '${t.files['b$i.dart']}int more() => 1;\n';
          }
          await check('its users edited');
          for (var i = 0; i < constants.length; i++) {
            t.files['a$i.dart'] = '${first}const Object v = 1;\n';
          }
          await check('put right');
          for (var i = 0; i < constants.length; i++) {
            t.files['a$i.dart'] = before['a$i.dart']!;
          }
          await check('broken again');
        },
      );
    }

    for (final fine in [false, true]) {
      test(
        'finds the same where a default value that is an error is used, '
        'whatever was checked before (fine-grained dependencies: $fine)',
        timeout: longTest,
        () async {
          final name = 'gdefault$fine';
          final first =
              '// ignore_for_file: ${_brokenConstantCodes.join(', ')}\n';
          // Its user in m is checked after a and before z.
          final RequestTarget t = target(name)
            ..files.addAll({
              for (final (int i, (String declared, String user))
                  in _brokenDefaults.indexed)
                for (final where in ['a', 'z']) ...{
                  '$where$i.dart': '$first$declared\n',
                  'm$where$i.dart': "import '$where$i.dart';\n$user\n",
                },
            });
          final DiskTier disk = _diskTier(
            p.join(tmp.path, '${name}_disk'),
            maxBytes: 256 << 20,
          );
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine, disk: disk);
          Future<void> check(String step) async {
            printOnFailure(step);
            final RequestRun r = await runLettingGo(
              t,
              caches,
              exact: false,
              lost: true,
            );
            // The names of the files make no difference.
            List<String> of(String where) => [
              for (final String line in r.printed.split('\n'))
                if (line.contains('/m$where'))
                  line.replaceFirst('/m$where', '/m'),
            ];
            expect(of('a'), unorderedEquals(of('z')));
            for (var i = 0; i < _brokenDefaults.length; i++) {
              expect(of('a'), contains(contains('/m$i.dart')));
            }
            await disk.flush();
            final AnalysisCache other = newCaches(fine: fine, disk: disk).going;
            expect((await run(t, cache: other)).printed, r.printed);
          }

          await check('new');
          for (final String file in [...t.files.keys]) {
            if (!file.startsWith('m')) continue;
            t.files[file] = '${t.files[file]}int more() => 1;\n';
          }
          // Those that declare the default values are not checked again.
          await disk.flush();
          final AnalysisCache other = newCaches(fine: fine, disk: disk).going;
          expect((await run(t, cache: other)).printed, (await run(t)).printed);
          await check('users edited');
        },
      );
    }

    for (final fine in [false, true]) {
      test(
        'finds the same where the check of a library has constants evaluated '
        'that use a default value that is an error, whatever was checked '
        'before (fine-grained dependencies: $fine)',
        timeout: longTest,
        () async {
          final name = 'gorder$fine';
          final RequestTarget t = target(name)
            ..options =
                'linter:\n  rules:\n    - avoid_redundant_argument_values\n'
                '    - prefer_const_constructors\n';
          final Map<String, String> files = {
            for (final (int i, (_, Map<String, String> texts))
                in _defaultsInConstants.indexed)
              ..._inEveryOrder('s$i', texts),
          };
          t.files.addAll(files);
          final DiskTier disk = _diskTier(
            p.join(tmp.path, '${name}_disk'),
            maxBytes: 256 << 20,
          );
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine, disk: disk);
          Future<void> check(String step) async {
            printOnFailure(step);
            final RequestRun r = await runLettingGo(
              t,
              caches,
              exact: false,
              lost: true,
            );
            for (final (int i, (String finding, Map<String, String> texts))
                in _defaultsInConstants.indexed) {
              final List<List<String>> found = _foundInEveryOrder(
                r.printed,
                's$i',
                texts,
              );
              for (final of in found) {
                expect(of, unorderedEquals(found.first), reason: '$texts');
              }
              expect(found.first, contains(contains(finding)));
            }
            await disk.flush();
            final AnalysisCache other = newCaches(fine: fine, disk: disk).going;
            expect((await run(t, cache: other)).printed, r.printed);
          }

          await check('new');
          for (final file in ['u.dart', 'd.dart']) {
            for (final MapEntry(:key, :value) in files.entries) {
              if (key.endsWith(file)) t.files[key] = '$value// Edited.\n';
            }
            await check('$file edited');
          }
        },
      );
    }

    // Every check of a library that has one goes over all of its cycle.
    test(
      'restores default values only in a cycle that is not too large',
      () async {
        Future<List<String>> found(String declaring, int libraries) async {
          final List<String> ring = [
            declaring,
            for (var i = 1; i < libraries; i++) 'ring$i.dart',
          ];
          final RequestTarget t = target('gring$libraries${declaring[0]}')
            ..files.addAll({
              for (final (int i, String file) in ring.indexed)
                file: "import '${ring[(i + 1) % libraries]}';\n",
              'm.dart': "import '$declaring';\n$_usesC\n",
            });
          t.files[declaring] =
              '${t.files[declaring]}${_brokenDefaults.first.$1}\n';
          final RequestRun r = await run(t);
          return [
            for (final String line in r.printed.split('\n'))
              if (line.contains('/m.dart') && line.contains('error -'))
                line.substring(line.indexOf('/m.dart')),
          ];
        }

        const int most = mostInRestoredCycle;
        expect(await found('a.dart', most), await found('z.dart', most));
        // As the analyzer finds it.
        expect(
          await found('a.dart', most + 1),
          isNot(await found('z.dart', most + 1)),
        );
      },
      timeout: longTest,
    );

    for (final fine in [false, true]) {
      test(
        'finds the same without the generated files, with a part of the '
        'package in another target (fine-grained dependencies: $fine)',
        timeout: longTest,
        () async {
          final name = 'gsplit$fine';
          final other = Directory(p.join(tmp.path, '${name}_other'))
            ..createSync(recursive: true);
          const base = 'class Base {\n  int get base => 1;\n}\n';
          await summarizeDep(other, base, packageName: name);
          final RequestTarget t = target(name)
            ..summaries.add(p.join(other.path, 'dep.sum'))
            ..files.addAll({
              for (var i = 0; i < 3; i++) ...{
                'model$i.dart':
                    '''
import 'package:$name/d.dart';
import 'annotations.g.dart';
part 'model$i.g.dart';
@generated
class Model$i extends Base {
  @Key(name: 'x')
  final int x = 1;
  int m() => _read(this);
}
const Object shown = generatedValue;
''',
                'user$i.dart':
                    '''
import 'package:$name/d.dart';
import 'model$i.dart';
int use(Model$i m, Base b) => m.m() + m.base + b.base;
const list = [shown];
''',
              },
            });
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine);
          final printed = <String>{};
          Future<void> check(String step) async {
            printOnFailure(step);
            final RequestRun r = await runLettingGo(t, caches, exact: false);
            expect(r.timing, contains('let_go'));
            printed.add(r.printed);
          }

          await check('new');
          final String user = t.files['user0.dart']!;
          t.files['user0.dart'] = '${user}int more() => shown;\n';
          await check('a user edited');
          t.files['model0.g.dart'] =
              "part of 'model0.dart';\nint _read(Model0 m) => 1;\n";
          await check('a part generated');
          t.files['annotations.g.dart'] =
              'const generated = 1;\nconst generatedValue = 2;\n'
              'class Key {\n  const Key({this.name});\n  final String? name;\n}\n';
          await check('the annotations generated');
          t.files
            ..remove('model0.g.dart')
            ..remove('annotations.g.dart');
          await check('both gone');
          await summarizeDep(
            other,
            base.replaceFirst('int get base => 1', "String get base => ''"),
            packageName: name,
          );
          await check('the other target edited');
          expect(printed, hasLength(5));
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
          final RequestTarget t = target('gone$disk')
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
                    ? _diskTier(
                        p.join(tmp.path, 'gone_disk'),
                        maxBytes: 64 << 20,
                      )
                    : null,
              );
          Future<List<String>> ask({required bool lettingGo}) async {
            letGoForTesting = lettingGo ? _always : _never;
            addTearDown(() => letGoForTesting = null);
            final RequestRun r = await run(t, cache: caches.going);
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
      test('finds a type alias that refers to itself each time '
          '(fine-grained dependencies: $fine)', () async {
        final RequestTarget t = target('galias$fine')
          ..files.addAll({
            'two.dart': 'typedef A = B;\ntypedef B = A;\n',
            'far1.dart': "import 'far2.dart';\ntypedef Far1 = Far2;\n",
            'far2.dart':
                "import 'far1.dart' as p;\ntypedef Far2 = List<p.Far1>;\n",
            'bound.dart':
                'typedef D = C;\nclass C<T extends D> {}\n'
                'typedef E<T extends E<int>> = int;\n',
            'lib.dart': "part 'part.dart';\n",
            'part.dart': "part of 'lib.dart';\n\ntypedef void P(P p);\n",
            // The analyzer loads it as a library of its own.
            'alone.dart': "part of 'none.dart';\n\ntypedef Q = Q Function();\n",
            'function.dart': 'typedef F = F Function();\n',
            // It is dynamic where it is used, and no function.
            'user.dart':
                "import 'function.dart';\nint use(F f) => f;\n"
                'class U<T> {\n  late F f;\n}\n',
            'far_user.dart':
                "import 'user.dart';\nint farUse(U<int> u) => u.f;\n",
          });
        final DiskTier disk = _diskTier(
          p.join(tmp.path, 'galias_store$fine'),
          maxBytes: 64 << 20,
        );
        for (final edited in ['', 'user.dart', 'function.dart', 'far1.dart']) {
          final ({AnalysisCache going, AnalysisCache staying}) caches =
              newCaches(fine: fine, disk: disk);
          // A new worker, and then edits.
          for (final comment in ['', '// One.\n', '// Two.\n']) {
            for (final String name in t.files.keys.toList()) {
              if (edited.isEmpty || name == edited) {
                t.files[name] = '${t.files[name]}$comment';
              }
            }
            final RequestRun r = await runLettingGo(t, caches, exact: false);
            expect(
              'type_alias_cannot_reference_itself'.allMatches(r.printed).length,
              9,
              reason: r.printed,
            );
            expect(r.printed, isNot(contains('user.dart')));
          }
        }
      }, timeout: longTest);

      test('waits until what was linked is on disk '
          '(fine-grained dependencies: $fine)', () async {
        final RequestTarget t = target('gdisk$fine')
          ..files.addAll(chain('w', 20));
        final ({AnalysisCache going, AnalysisCache staying}) caches = newCaches(
          fine: fine,
          disk: _diskTier(
            p.join(tmp.path, 'gdisk_store$fine'),
            maxBytes: 64 << 20,
          ),
        );
        // As when the cycles are too large for what is kept in memory.
        final RequestRun r = await runLettingGo(
          t,
          caches,
          now: () {
            caches.going.store.evictCold();
            return true;
          },
        );
        expect(timingCount(r.timing, 'let_go'), greaterThan(20));
        expect(timingCount(r.timing, 'linked_again'), 0);
      });

      test('links again what the store lost '
          '(fine-grained dependencies: $fine)', () async {
        final RequestTarget t = target('glost$fine')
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
          final RequestRun r = await runLettingGo(
            t,
            caches,
            now: lose,
            exact: false,
            lost: true,
          );
          if (edit.isEmpty) {
            expect(timingCount(r.timing, 'linked_again'), greaterThan(0));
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
      final RequestTarget t = target('gown_user')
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
      final RequestRun r = await runBoth(t, cache);
      expect(made, isTrue);
      expect(r.timing, contains('reopen=stale'));
      expect(r.printed, contains('u.dart'));
    });

    for (final fine in [false, true]) {
      for (final seed in [1, 2, 3]) {
        test(
          'finds what any edits reach (fine-grained dependencies: $fine, '
          'seed $seed)',
          timeout: longTest,
          () async {
            final random = Random(seed);
            final dep = Directory(p.join(tmp.path, 'grandom$fine$seed'))
              ..createSync(recursive: true);
            final Map<String, String> now = {
              for (final MapEntry(:key, :value) in apiEditVariants.entries)
                key: value[0],
              'q.dart': supertypeVariants[0],
            };
            await summarizeLibraries(dep, now);
            final RequestTarget t = target('grandom_user$fine$seed')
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
                      ? _diskTier(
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
                    edit({'q.dart': supertypeVariants}, now);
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
}

/// A [DiskTier] that has written everything before the test ends: Windows does
/// not delete a folder in which a file is open.
DiskTier _diskTier(String dir, {required int maxBytes}) {
  final disk = DiskTier(dir, maxBytes: maxBytes);
  addTearDown(disk.flush);
  return disk;
}

bool _always() => true;
bool _never() => false;

/// Texts of libraries whose classes are made of each other's across files: in
/// `q.dart` a supertype, in `ds` to `du` one import cycle whose classes are
/// asked for from both sides.
final Map<String, List<String>> _inheritanceEditVariants = {
  'q.dart': supertypeVariants,
  'below.dart': [
    for (final shape in shapesBelow)
      "import 'q.dart';\nmixin P {\n  int m() => 1;\n}\n$shape\n",
  ],
  'below_dep.dart': [
    for (final shape in shapesBelow)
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

/// What a library declares with a default value that is an error, and what
/// uses it elsewhere, where it has an error whatever was checked before.
const _brokenDefaults = <(String, String)>[
  ('class C {\n  const C([this.o = nothing]);\n  final Object o;\n}', _usesC),
  ('class C {\n  const C({this.o = nothing});\n  final Object o;\n}', _usesC),
  ('class C {\n  const C([this.o = nothing()]);\n  final Object o;\n}', _usesC),
  (
    'class C {\n  const C([Object p = nothing]) : o = p;\n  final Object o;\n}',
    _usesC,
  ),
  (
    'class C {\n  const C.of([this.o = nothing]);\n'
        '  const C() : this.of();\n  final Object o;\n}',
    _usesC,
  ),
  (
    'class C {\n  const C.of([this.o = nothing]);\n'
        '  const factory C([Object o]) = C.of;\n  final Object o;\n}',
    _usesC,
  ),
  ('$_wrongD\nclass C extends D {\n  const C([super.o]);\n}', _usesC),
  (
    'class C<T> {\n  const C([this.o = nothing]);\n  final Object o;\n}',
    _usesC,
  ),
  (
    'enum E {\n  a;\n\n  const E([this.o = nothing]);\n  final Object o;\n}',
    'const Object v = E.a;\nconst int i = v as int;',
  ),
  // One the analyzer evaluates with the other, which is an error; it goes over
  // them as they are declared.
  ('$_wrongD\n$_usesD', _twoCs),
  ('$_usesD\n$_wrongD', _twoCs),
  (
    '$_extensionTypes\nextension type const C._(Object o) {\n'
        '  const C([Object o = nothing]) : this._(o);\n}',
    _usesC,
  ),
  (
    '$_extensionTypes\nextension type const D([Object? o = nothing]) {}\n'
        '$_usesD',
    _twoCs,
  ),
];

const _wrongD =
    'class D {\n  const D([this.o = nothing]);\n  final Object o;\n}';

const _usesD =
    'class C {\n  const C([this.d = const D()]);\n  final Object? d;\n}';

const _extensionTypes = '// @dart=3.3';

const _usesC = 'const Object? v = C();\nconst int i = v as int;';

const _twoCs = 'const m = {C(): 1, C(D()): 2};';

/// Constants that use a default value that is an error, which a lint rule has
/// evaluated in the check of the library that declares it, or which are
/// themselves default values, and not of a constant constructor; and what is
/// found wherever the files are in the order they are checked in. `@d@` is the
/// name of the file of `d`.
const _defaultsInConstants = <(String, Map<String, String>)>[
  (
    'const_eval_throws_exception',
    {
      'd': "import '@c@';\n$_wrongD\nObject z() => C();",
      'c': "import '@d@';\n$_usesD",
      'u': "import '@c@';\nimport '@d@';\n$_twoCs\n$_usesC",
    },
  ),
  (
    'const_eval_throws_exception',
    {
      'd':
          "import '@c@';\n$_wrongD\nclass K {\n  const K(this.o);\n"
          '  final Object? o;\n}\nObject z(int i) => [K(v), i];',
      'c': "import '@d@';\nconst Object v = D();",
      'u':
          "import '@c@';\nimport '@d@';\nconst m = {v: 1, D(): 2};\n"
          'const int i = v as int;',
    },
  ),
  (
    'const_eval_throws_exception',
    {
      'd': "import '@c@';\n$_wrongD\nvoid z() => f(const D());",
      'c': "import '@d@';\nvoid f([Object? d = const D()]) {}",
      'u': "import '@c@';\nimport '@d@';\nvoid y() => f(const D());",
    },
  ),
  (
    'undefined_identifier',
    {
      'd': '$_wrongD\nvoid f([Object? d = const D()]) {}',
      'u': "import '@d@';\nvoid y() => f(const D());",
    },
  ),
  (
    'undefined_identifier',
    {
      'd':
          '$_wrongD\nclass M {\n  void f([Object? d = const D()]) {}\n'
          '  static void s([Object? d = const D()]) {}\n}',
      'u':
          "import '@d@';\nvoid y() {\n  M().f(const D());\n"
          '  M.s(const D());\n}',
    },
  ),
  (
    'undefined_identifier',
    {
      'd':
          '$_wrongD\nclass M {\n  M([this.d = const D()]);\n'
          '  Object? d;\n}',
      'u': "import '@d@';\nObject y() => M(const D());",
    },
  ),
  (
    'undefined_identifier',
    {
      'd':
          '$_wrongD\nclass M {\n  M([this.d = const D()]);\n'
          '  Object? d;\n}',
      'e': "import '@d@';\nclass N extends M {\n  N([super.d]);\n}",
      'u': "import '@d@';\nimport '@e@';\nObject y() => N(const D());",
    },
  ),
  (
    'equal_keys_in_const_map',
    {
      'l': "part '@p@';\npart '@q@';",
      'p': "part of '@l@';\n$_wrongD",
      'q': "part of '@l@';\n$_usesD\nvoid f([Object? d = const D()]) {}",
      'u': "import '@l@';\n$_twoCs\nvoid y() => f(const D());",
    },
  ),
  (
    'equal_keys_in_const_map',
    {
      'd':
          'class A {\n  const A([this.o = nothing]);\n  final Object o;\n}\n'
          'class D extends A {\n  const D([super.o]);\n}\n$_usesD',
      'u': "import '@d@';\n$_twoCs",
    },
  ),
];

/// The files [texts] gives, by the letters that end their names, once for every
/// order their libraries can be in. They have [id] in their names.
Map<String, String> _inEveryOrder(String id, Map<String, String> texts) => {
  for (final (int i, List<String> order) in _ordersOf(texts).indexed)
    for (final MapEntry(:key, :value) in texts.entries)
      _nameIn(id, i, order, key): '$value\n'.replaceAllMapped(
        RegExp('@([a-z])@'),
        (match) => _nameIn(id, i, order, match[1]!),
      ),
};

/// What [printed] says of the files [_inEveryOrder] gives, for every order.
List<List<String>> _foundInEveryOrder(
  String printed,
  String id,
  Map<String, String> texts,
) => [
  for (final (int i, _) in _ordersOf(texts).indexed)
    [
      for (final String line in printed.split('\n'))
        if (line.contains('/${id}_${i}_'))
          line.replaceAll(RegExp('${id}_${i}_[0-9]'), ''),
    ],
];

String _nameIn(String id, int i, List<String> order, String key) =>
    '${id}_${i}_${order.contains(key) ? order.indexOf(key) : 9}$key.dart';

/// The orders the libraries of [texts] can be in; parts are not checked by
/// themselves.
List<List<String>> _ordersOf(Map<String, String> texts) {
  List<List<String>> orders(List<String> of) => of.isEmpty
      ? [[]]
      : [
          for (final String first in of)
            for (final List<String> rest in orders([...of]..remove(first)))
              [first, ...rest],
        ];
  return orders([
    for (final MapEntry(:key, :value) in texts.entries)
      if (!value.startsWith('part of')) key,
  ]);
}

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
