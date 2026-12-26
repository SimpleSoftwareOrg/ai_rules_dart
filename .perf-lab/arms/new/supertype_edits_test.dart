// The `analyzer_summary` worker's analyze sessions (`analysis_cache.dart`) after
// edits of a supertype: they find what a request without one does, also where
// the worker lets go of what it loaded (`library_loading.dart`).
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analysis_session_test_support.dart';
import 'library_loading.dart' show letGoForTesting;

/// The classes below the supertype: every second one of [shapesBelow], or those
/// that get to it by way of other libraries. All in one test took minutes on
/// Windows.
enum _Below { even, odd, inSeveral }

void main() {
  setUpRequests(
    () => Directory.systemTemp.createTempSync('supertype_edits_test'),
  );

  // What the check of a class finds of its supertypes, which it does not ask
  // for by name: where they are, and how they get to it.
  for (final fine in [false, true]) {
    for (final (bool fromDep, _Below below) in [
      for (final fromDep in [false, true])
        for (final _Below below in _Below.values) (fromDep, below),
    ]) {
      test(
        'finds what an edit of a supertype means for the classes below it '
        '(fine-grained dependencies: $fine, in a dependency: $fromDep, '
        '${below.name})',
        timeout: longTest,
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
          final dep = Directory(
            p.join(tmp.path, 'super$fine$fromDep${below.name}'),
          )..createSync(recursive: true);
          final q = "import '${fromDep ? 'package:dep/' : ''}q.dart';\n";
          const own = 'mixin P {\n  int m() => 1;\n}\n';
          final RequestTarget t = target('super_user$fine$fromDep${below.name}')
            ..options =
                'linter:\n  rules:\n    - annotate_overrides\n'
                '    - avoid_renaming_method_parameters\n'
                '    - unnecessary_overrides\n'
            ..files.addAll({
              if (below != _Below.inSeveral)
                for (final (int i, String shape) in shapesBelow.indexed)
                  if (i.isEven == (below == _Below.even))
                    'shape$i.dart': '$q$own$shape\n',
              if (below == _Below.inSeveral) ...{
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
              },
            });
          if (fromDep) {
            t
              ..summaries.add(p.join(dep.path, 'dep.sum'))
              ..digests.add(p.join(dep.path, 'dep.digest'));
          }
          for (final (int step, String text) in supertypeVariants.indexed) {
            printOnFailure('step $step: $text');
            if (fromDep) {
              await summarizeLibraries(dep, {'q.dart': text});
            } else {
              t.files['q.dart'] = text;
            }
            final RequestRun r = await runBoth(t, cache);
            if (step > 0 && fine) {
              expect(r.timing, matches('session=(hit|swapped)'));
            }
            letGoForTesting = () => true;
            final RequestRun going = await run(t, cache: goingCache);
            letGoForTesting = null;
            expect(going.printed, r.printed);
            expect(going.timing, contains('let_go'));
          }
        },
      );
    }
  }
}
