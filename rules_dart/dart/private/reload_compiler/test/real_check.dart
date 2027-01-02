/// Checks that a parser finds every kind of declaration, and that every kind of
/// edit finds a place: what `real` needs, without the packages.
library;

import 'real_edits.dart';
import 'real_source.dart';

const Map<String, String> _files = {
  '/app/lib/a.dart': '''
import 'b.dart';
export 'b.dart' show F, B;

@Deprecated('no')
int variable = 1;
const constant = 'a';
num function(int a, [int b = 2]) => a;
int noParameters() {
  return 3;
}
get untyped => 4;
set setter(Object? v) {}
typedef Alias = List<int>;
class Mixed = B with M;
mixin M on B {
  int? count;
}
abstract interface class C<T extends num> extends B implements I, J {
  const C(this.field, {this.named = true, required super.key});
  C.other() : field = 1;
  factory C.made() => throw 0;
  final int field;
  var open = 2;
  static int counter = 0;
  static const List<int> limit = [1];
  Map<int, String> method(int a) {
    return const {};
  }
  static void helper() {}
  bool operator ==(Object other) => false;
  int get getter => 5;
}
enum E { one(1), @Deprecated('no') two(2); const E(this.value); final int value; }
extension X on int {
  int get twice => this * 2;
}
extension type const Y(int it) implements int {}
void named({int a = 1, required String b}) {}
''',
  '/app/lib/b.dart': '''
class B { const B({this.key}); final Object? key; int count = 0; }
class I {}
class J {}
typedef F = int Function();
final k = C.limit;
''',
};

/// What is wrong, in words; nothing when all is right.
List<String> checkRealEdits() {
  final wrong = <String>[];
  final program = RealProgram(_files);
  final index = ProgramIndex();
  final List<String> paths = index.reach(program, '/app/lib/a.dart').toList()
    ..sort();
  if (paths.length != 2) wrong.add('the files that lead to others: $paths');
  final Set<Kind> found = {
    for (final path in paths)
      for (final (Kind kind, _, _) in index.file(path).places) kind,
  };
  for (final Kind kind in Kind.values) {
    if (!found.contains(kind)) wrong.add('no ${kind.name} was found');
  }
  for (final String kind in EditSource.kinds) {
    RealEdit? edit;
    for (var seed = 0; edit == null && seed < 40; seed++) {
      final source = EditSource(seed, index)..paths = paths;
      edit = source.edit(program, kind);
    }
    if (edit == null) {
      wrong.add('no place for the edit "$kind"');
      continue;
    }
    // What an edit leaves has to be readable, right or not.
    ProgramIndex().update(edit.after, paths);
  }
  return wrong;
}
