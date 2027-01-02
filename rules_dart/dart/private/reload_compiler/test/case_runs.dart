/// Runs the fixed cases, and the check of the comparison itself.
library;

import 'dart:typed_data';

import 'cases.dart';
import 'compiler.dart';
import 'image.dart';
import 'session.dart';

/// What the two compilers differ in after the edits of [c], or null.
///
/// Throws a [StateError] when the case itself is wrong: it has to begin
/// without errors.
Future<String?> runCase(Uint8List platform, Case c) async {
  final List<Map<String, String>> steps = c.steps;
  final Session session = await Session.start(
    platform,
    steps.first,
    fromKernel: c.fromKernel,
  );
  final edits = <Step>[
    for (var i = 0; i < c.edits.length; i++)
      Step(
        steps[i + 1],
        what: 'edit $i',
        restart: c.restart.contains(i),
        reject: c.reject.contains(i),
      ),
    // The app starts again: the whole program, as the server writes it.
    Step(steps.last, what: 'restart', restart: true),
  ];
  for (final edit in edits) {
    try {
      final String? fault = await session.take(edit);
      if (fault != null) return '${edit.what}: $fault';
    } on StockFault catch (fault) {
      return '${edit.what}: $fault';
    }
  }
  return null;
}

/// Runs the cases that [only] names, or all. Gives what is wrong: a case that
/// does not pass and is not open, or, with a rule in [broken], one that needs
/// it and passes without it.
Future<List<String>> runCases(
  Uint8List platform, {
  required void Function(String line) log,
  String? only,
  String? broken,
  bool all = false,
}) async {
  final wrong = <String>[];
  bool any = broken == null || broken == 'throw';
  for (final Case c in cases) {
    if (only != null && !c.name.contains(only)) continue;
    final throws = broken == 'throw';
    final bool needs = broken == null || c.rules.contains(broken);
    if (!all && (throws ? c.rules.isEmpty : !needs)) continue;
    final String? fault = await runCase(platform, c);
    if (broken != null && !throws) {
      any = any || needs;
      log('${fault == null ? 'NOT NOTICED' : 'noticed'}: ${c.name}');
      if (fault == null && needs) {
        wrong.add('"${c.name}" passes without $broken');
      }
    } else if (c.open != null && !throws) {
      log('${fault == null ? 'CURED' : 'open'}: ${c.name} (${c.open})');
      if (fault != null) log(fault);
    } else {
      log('${fault == null ? 'same' : 'FAULT'}: ${c.name}');
      if (fault != null) wrong.add('"${c.name}": $fault');
    }
  }
  if (!any) wrong.add('no case needs the rule $broken');
  return wrong;
}

/// Shows that the comparison sees what it is there for. Gives what it missed.
Future<List<String>> checkComparison(Uint8List platform) async {
  Future<Map<String, LibraryImage>> app(Map<String, String> files) async {
    final compiler = AppCompiler(
      TestFiles(platform)..replace(Case('', files, const []).steps.first),
      stock: true,
    );
    await compiler.compile();
    if (compiler.errors.isNotEmpty) throw StateError(compiler.errors.first);
    return compiler.next;
  }

  const a = 'package:app/a.dart';
  const b = 'package:app/b.dart';
  const fields =
      'class F { final x = 1; final y = 2; int m() => 1; n() {} } '
      'typedef R = (int, {int n});';
  const files = {
    'a': 'const k = 1; int f() => 1; $fields',
    'b': "import 'a.dart'; const v = [k]; final w = [f]; const Object r = <R>[];",
    'c': "export 'a.dart';",
  };
  final Map<String, LibraryImage> right = await app(files);
  final wrong = <String>[];
  void expect(
    String what,
    Map<String, LibraryImage> actual,
    List<String> places,
  ) {
    final List<String> found = compare(
      right,
      actual,
      Session.entry,
    ).differences;
    final bool isRight =
        found.length == places.length &&
        places.every((p) => found.any((f) => f.startsWith(p)));
    if (!isRight) wrong.add('$what: expected $places, found $found');
  }

  expect('the same program', await app(files), const []);

  // b has the old value of k, or the old type of f, and is right otherwise.
  final Map<String, LibraryImage> value = await app({
    ...files,
    'a': 'const k = 2; int f() => 1; $fields',
  });
  expect('a wrong constant', {...right, b: value[b]!}, ['$b, field v']);
  final Map<String, LibraryImage> type = await app({
    ...files,
    'a': 'const k = 1; num f() => 1; $fields',
  });
  expect(
    'a wrong type in a constant',
    {...right, b: type[b]!},
    ['$b, field w'],
  );

  final Map<String, LibraryImage> record = await app({
    ...files,
    'a':
        'const k = 1; int f() => 1; '
        '${fields.replaceFirst('});', '})?;')}',
  });
  expect(
    'a wrong record type in a constant',
    {...right, b: record[b]!},
    ['$b, field r'],
  );

  expect('a missing library', {...right}..remove(b), ['$b is missing']);
  final Map<String, LibraryImage> more = await app({
    ...files,
    'main':
        "import 'a.dart' as a; import 'b.dart' as b; import 'c.dart' as c; "
        "import 'd.dart' as d; void main() {}",
    'd': '',
  });
  expect(
    'a library too many',
    {...right, ...more},
    [
      'package:app/d.dart should not be',
      'package:app/main.dart, \n',
      'package:app/main.dart, Method main',
    ],
  );

  final Map<String, LibraryImage> exported = await app({
    ...files,
    'a': 'const k = 1; int f() => 1; $fields int g() => 1;',
  });
  expect(
    'another export',
    {...right, 'package:app/c.dart': exported['package:app/c.dart']!},
    ['package:app/c.dart, \n'],
  );

  final LibraryImage image = right[a]!;
  final int x = image.order.indexOf('F: field x');
  final int y = image.order.indexOf('F: field y');
  final List<String> changedOrder = [...image.order];
  changedOrder[x] = image.order[y];
  changedOrder[y] = image.order[x];
  expect(
    'another order of fields',
    {...right, a: image.withOrder(order: changedOrder)},
    ['$a, order of fields'],
  );

  final Comparison methods = compare(right, {
    ...right,
    a: image.withOrder(procedures: image.procedures.reversed.toList()),
  }, Session.entry);
  if (methods.differences.isNotEmpty || methods.otherOrder != 1) {
    wrong.add('another order of methods is a count, and no difference');
  }
  return wrong;
}
