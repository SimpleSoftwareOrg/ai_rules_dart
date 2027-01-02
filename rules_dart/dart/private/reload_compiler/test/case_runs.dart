/// Runs the fixed cases, and the check of the comparison itself.
library;

import 'dart:typed_data';

import 'cases.dart';
import 'compiler.dart';
import 'image.dart';
import 'program.dart';
import 'session.dart';

/// What the two compilers differ in after the edits of [c], or null, and what
/// [Session.missed] has of it.
///
/// Throws a [StateError] when the case itself is wrong: it has to begin
/// without errors.
Future<(String?, {String? missed})> runCase(
  Uint8List platform,
  Case c, {
  bool goesOn = false,
  void Function(String line)? log,
}) async {
  final List<Map<String, String>> steps = c.steps;
  final Session session = await Session.start(
    platform,
    steps.first,
    fromKernel: c.fromKernel,
    tracksWidgets: c.tracksWidgets,
    goesOn: goesOn,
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
  for (final (int i, Step edit) in edits.indexed) {
    try {
      String? fault = await session.take(edit);
      log?.call('  ${edit.what}: ${session.errors}');
      for (final (String inside, String expression)
          in c.evaluated[i] ?? const []) {
        fault ??= await session.evaluate(inside, expression);
      }
      if (fault == null) continue;
      return ('${edit.what}: $fault', missed: session.missed);
    } on StockFault catch (fault) {
      if (c.isStockWrong && !fault.isCrash) return const (null, missed: null);
      return ('${edit.what}: $fault', missed: session.missed);
    }
  }
  return (
    c.isStockWrong ? 'the stock compiler is not wrong any more' : null,
    missed: session.missed,
  );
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
  bool show = false,
}) async {
  final wrong = <String>[];
  bool any = broken == null || broken == 'throw';
  for (final Case c in cases) {
    if (only != null && !c.name.contains(only)) continue;
    final throws = broken == 'throw';
    final bool needs = broken == null || c.rules.contains(broken);
    if (!all && (throws ? c.rules.isEmpty : !needs)) continue;
    final (String? fault, :String? missed) = await runCase(
      platform,
      c,
      goesOn: isLess || c.open != null && !throws,
      log: show ? log : null,
    );
    if (fault != null && (isLess || missed != null)) {
      wrong.add('"${c.name}" is wrong after a restart: $fault');
    }
    if (isLess) {
      any = any || needs;
      log('${missed == null ? 'NOT NOTICED' : 'noticed'}: ${c.name}');
      if (missed == null && needs) {
        wrong.add('"${c.name}" passes without $broken');
      }
    } else if (c.open != null && !throws) {
      final String? shown = missed ?? fault;
      log('${shown == null ? 'CURED' : 'open'}: ${c.name} (${c.open})');
      if (shown != null) {
        log(shown);
      } else {
        wrong.add('"${c.name}" is cured: take its mark `open` away');
      }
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
    'm1': 'library m; class U { const U(); }',
    'm2': 'library m; class U { const U(); }',
    'n':
        "import 'm1.dart' as p; import 'm2.dart' as q; "
        'final u = p.U(); const Object o = p.U(); p.U? w;',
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

  const n = 'package:app/n.dart';
  final Map<String, LibraryImage> other = await app({
    ...files,
    'n': files['n']!.replaceAll('p.', 'q.'),
  });
  expect(
    'classes of another library with the same name',
    {...right, n: other[n]!},
    ['$n, \n', '$n, field u', '$n, field o', '$n, field w'],
  );

  // The stock compiler's own type of a constructor of a widget, once the class
  // was compiled before its user.
  final tracked = TestFiles(platform, tracksWidgets: true);
  Map<String, String> user(String v) => Case('', {
    'w':
        "import '${Program.flutter.first}'; class W extends Widget { W(); } "
        'class V extends Widget { V({int? a, super.key}); }',
    'u': "import 'w.dart'; final v = W.new; final w = V.new; final x = $v;",
    'main': "import '${Program.flutter.last}'; import 'u.dart'; void main() {}",
  }, const []).steps.first;
  tracked.replace(user('1'));
  final later = AppCompiler(tracked, stock: true);
  await later.compile();
  later
    ..accept()
    ..invalidate(tracked.replace(user('2')));
  await later.compile();
  final fresh = AppCompiler(tracked, stock: true);
  await fresh.compile();
  final Comparison places = compare(fresh.next, later.next, Session.entry);
  if (places.trackedTypes != 2 || places.differences.isNotEmpty) {
    wrong.add(
      'the types of constructors of widgets: ${places.trackedTypes}, '
      '${places.differences}',
    );
  }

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
  const stock = ['a.dart:1:2: Error: x.\nmore', 'b.dart:1:1: Error: y.\n'];
  for (final (String what, List<String> told, List<bool> expected) in const [
    ('the same', stock, [false, false, false, false]),
    (
      'other context',
      ['a.dart:1:3: Error: x.', 'b.dart:1:1: Error: y.\n'],
      [false, false, false, true],
    ),
    ('fewer', ['a.dart:1:2: Error: x.\nmore'], [false, true, false, false]),
    (
      'one more',
      [...stock, 'c.dart:1:1: Error: z.'],
      [false, false, true, false],
    ),
    ('only unknown ones', ['b.dart:1:2: Error: x.'], [true, true, true, false]),
  ]) {
    final found = MessageComparison(stock, told);
    final List<bool> flags = [
      found.isFault,
      found.isFewer,
      found.isMore,
      found.isOtherContext,
    ];
    if ('$flags' != '$expected') {
      wrong.add('messages, $what: expected $expected, found $flags');
    }
  }
  return wrong;
}
