/// The libraries the tests of `analyzer_summary`'s fine-grained dependencies
/// edit at random.
library;

/// Libraries that depend on each other in every way a manifest records,
/// each with the texts an edit may give it.
const Map<String, List<String>> apiEditVariants = {
  'base.dart': [
    'class Base {\n  int m() => 1;\n  num get g => 1;\n}\n',
    'class Base {\n  int m() => 1;\n  num get g => 1;\n  int extra() => 1;\n}\n',
    'class Base {\n  num m() => 1;\n  num get g => 1;\n}\n',
    'class Base {\n  int m() => 1;\n}\n',
    'class Base {\n  int m() => 1;\n  num get g => 1;\n  int _p() => 1;\n}\n',
    'class Base {\n  Base();\n  Base.named(int x);\n  int m() => 1;\n  num g = 1;\n}\n',
    'abstract class Base {\n  int m() => 1;\n  num get g => 1;\n}\n',
    'class Top {}\nclass Base extends Top {\n  int m() => 1;\n  num get g => 1;\n}\n',
  ],
  'iface.dart': [
    'abstract class Iface {\n  num m();\n  Object get g;\n}\n',
    'abstract class Iface {\n  int m();\n  Object get g;\n}\n',
    'abstract class Iface {\n  num m();\n  num get g;\n  void z() {}\n}\n',
  ],
  'mid.dart': [
    "import 'base.dart';\nclass Mid extends Base {}\n",
    "import 'base.dart';\nclass Mid extends Base {\n  int own() => 1;\n}\n",
    "import 'base.dart';\nclass Mid extends Base {\n  int m() => 2;\n}\n",
    "import 'base.dart';\nclass Mid implements Base {\n  noSuchMethod(i) => null;\n}\n",
  ],
  'leaf.dart': [
    "import 'iface.dart';\nimport 'mid.dart';\nclass Leaf extends Mid implements Iface {}\nabstract class Both implements Mid, Iface {}\n",
    "import 'iface.dart';\nimport 'mid.dart';\nclass Leaf extends Mid implements Iface {\n  void l() {}\n}\nabstract class Both implements Iface, Mid {}\n",
  ],
  'mix.dart': [
    "import 'base.dart';\nmixin Mx on Base {\n  int x() => 1;\n}\nclass App = Base with Mx;\n",
    "import 'base.dart';\nmixin Mx on Base {\n  String x() => '';\n}\nclass App = Base with Mx;\n",
  ],
  'consts.dart': [
    'const a = 1;\nclass K {\n  static const k = 1;\n  const K([int v = 0]);\n}\n',
    'const a = 2;\nclass K {\n  static const k = 1;\n  const K([int v = 0]);\n}\n',
    "const a = 1;\nclass K {\n  static const k = 'k';\n  const K([int v = 0]);\n}\n",
    'const a = 1;\nint more() => 1;\nclass K {\n  static const k = 1;\n  const K([int v = 1]);\n}\n',
  ],
  'uses.dart': [
    "import 'consts.dart';\nconst b = a;\nvoid f([Object x = K.k]) {}\n@K(a)\nclass Noted {}\n",
    "import 'consts.dart';\nconst b = a;\nconst c = b;\nvoid f([Object x = K.k]) {}\n@K()\nclass Noted {}\n",
  ],
  'deep.dart': [
    "import 'uses.dart';\nconst d = b;\nconst e = d;\n",
    "import 'uses.dart';\nconst e = b;\nconst d = e;\n",
  ],
  'barrel.dart': [
    "export 'base.dart';\nexport 'consts.dart';\nexport 'ext.dart';\n",
    "export 'base.dart';\nexport 'consts.dart' hide K;\nexport 'ext.dart';\n",
    "@Deprecated('')\nexport 'base.dart';\nexport 'consts.dart';\n",
  ],
  'barrel2.dart': [
    "export 'barrel.dart';\n",
    "export 'barrel.dart';\nint own() => 1;\n",
  ],
  'ext.dart': [
    "import 'base.dart';\nextension E on Base {\n  int get e => 1;\n}\n",
    "import 'base.dart';\nextension E on Base {\n  num get e => 1;\n}\n",
    "import 'mid.dart';\nextension E on Mid {\n  int get e => 1;\n}\n",
  ],
  'etype.dart': [
    "import 'mid.dart';\nextension type Et(Mid it) implements Mid {}\n",
    "import 'mid.dart';\nextension type Et(Mid it) implements Mid {\n  int n() => 1;\n}\n",
  ],
  'sealed.dart': [
    "import 'iface.dart';\nsealed class S {}\nfinal class S1 extends S {}\nfinal class S2 extends S implements Iface {\n  noSuchMethod(i) => null;\n}\n",
    'sealed class S {}\nfinal class S1 extends S {}\n',
  ],
  'alias.dart': [
    "import 'leaf.dart';\ntypedef Fn = Leaf Function(Leaf);\nFn? fn;\n",
    "import 'leaf.dart';\ntypedef Fn = Leaf? Function(Leaf);\nFn? fn;\n",
  ],
  // What the constants of valued.dart are worth depends on whether a K is an I,
  // which nothing says but the initializers of the fields.
  'valued_type.dart': [
    'class I {}\nclass K implements I {}\n',
    'class I {}\nclass K {}\n',
  ],
  'valued_class.dart': [
    "import 'valued_type.dart';\nclass Valued {\n  final Object i = const <K>[] as List<I>;\n  const Valued();\n}\nclass Sub extends Valued {\n  const Sub();\n}\n",
    "import 'valued_type.dart';\nclass Valued {\n  final Object i = const <I>[] as List<K>;\n  const Valued();\n}\nclass Sub extends Valued {\n  const Sub();\n}\n",
    'class Valued {\n  const Valued();\n}\nclass Sub extends Valued {\n  const Sub();\n}\n',
  ],
  'valued.dart': [
    "import 'valued_class.dart';\nconst Object made = Sub();\nconst Object valued = made;\n",
  ],
  'clash.dart': [
    "import 'base.dart';\nclass Clash extends Base {}\n",
    "import 'base.dart';\nclass Clash extends Base {}\nint Clash() => 1;\n",
  ],
  'clashed.dart': [
    "import 'clash.dart';\nclass Clashed extends Clash {}\n",
    "import 'clash.dart';\nclass Clashed extends Clash {\n  int c = 0;\n}\n",
  ],
};

/// Libraries that use those of [apiEditVariants], as package `dep`'s, and
/// each other in ways whose findings an edit of either may change, each with
/// the texts an edit may give it.
const Map<String, List<String>> userEditVariants = {
  's_sub.dart': [
    "import 'package:dep/leaf.dart';\nclass Sub extends Leaf {}\n",
    "import 'package:dep/leaf.dart';\nclass Sub extends Leaf {\n  int own() => 1;\n}\n",
    "import 'package:dep/leaf.dart';\nclass Sub extends Leaf {\n  int m() => 3;\n}\n",
    "import 'package:dep/mid.dart';\nclass Sub extends Mid {}\n",
  ],
  's_calls.dart': [
    "import 's_sub.dart';\nint calls(Sub s) => s.m();\n",
    "import 's_sub.dart';\nnum calls(Sub s) => s.g;\n",
    "import 's_sub.dart';\nint calls(Sub s) => s.own() + s.extra();\n",
  ],
  's_infer.dart': [
    "import 's_calls.dart';\nfinal inferred = calls;\nvar listed = [calls];\n",
    "import 's_calls.dart';\nfinal inferred = [calls].first;\n",
  ],
  's_infer_use.dart': [
    "import 's_infer.dart';\nimport 's_sub.dart';\nint inferUse() => inferred(Sub());\n",
    "import 's_infer.dart';\nimport 's_sub.dart';\nnum inferUse() => inferred(Sub());\n",
  ],
  's_const.dart': [
    "import 'package:dep/deep.dart';\nconst sd = d;\nconst int se = e;\n",
    "import 'package:dep/uses.dart';\nconst sd = b;\nconst se = 2;\n",
  ],
  's_const_use.dart': [
    "import 's_const.dart';\nint constUse(int v) => switch (v) { sd => 1, se => 2, _ => 3 };\n",
    "import 's_const.dart';\nconst int two = sd + se;\n",
  ],
  's_switch.dart': [
    "import 'package:dep/sealed.dart';\nint sw(S s) => switch (s) { S1() => 1 };\n",
    "import 'package:dep/sealed.dart';\nint sw(S s) => switch (s) { S1() => 1, S2() => 2 };\n",
  ],
  's_barrel.dart': [
    "export 'package:dep/barrel2.dart';\nexport 's_sub.dart';\n",
    "export 'package:dep/barrel2.dart' show Base, E;\n",
    "export 's_sub.dart';\nint a() => 1;\n",
  ],
  's_barrel_use.dart': [
    "import 's_barrel.dart';\nint barrelUse(Base x) => x.e + a;\n",
    "import 's_barrel.dart';\nimport 's_own.dart';\nint barrelUse() => own() + a;\n",
  ],
  's_valued.dart': [
    "import 'package:dep/valued.dart';\nconst values = {valued: 1, valued: 2};\n",
    "import 's_valued_own.dart';\nconst values = {ownValued: 1, ownValued: 2};\n",
  ],
  's_valued_own.dart': [
    "import 'package:dep/valued_type.dart';\nclass Own {\n  final Object i = const <K>[] as List<I>;\n  const Own();\n}\nconst Object ownValued = Own();\n",
    "import 'package:dep/valued_type.dart';\nclass Own {\n  final Object i = const <I>[] as List<K>;\n  const Own();\n}\nconst Object ownValued = Own();\n",
    'class Own {\n  const Own();\n}\nconst Object ownValued = Own();\n',
  ],
  's_own.dart': ['int own() => 1;\n', 'int own() => 1;\nint a = 2;\n'],
  's_lib.dart': [
    "import 'package:dep/leaf.dart';\npart 's_part.dart';\nint _hidden() => 1;\nint lib(Leaf l) => l.m();\n",
    "import 'package:dep/mid.dart';\npart 's_part.dart';\nint _hidden() => 1;\n",
    "import 'package:dep/leaf.dart';\nint _hidden() => 1;\n",
  ],
  's_part.dart': [
    "part of 's_lib.dart';\nint part(Leaf l) => l.m() + _hidden();\n",
    "part of 's_lib.dart';\nint part() => 1;\n",
    'int part() => 1;\n',
    "part of 's_own.dart';\nint part() => 1;\n",
  ],
  's_part_user.dart': [
    "import 's_part.dart';\nint partUser() => part();\n",
    "import 's_lib.dart';\nint partUser() => part();\n",
    "import 's_part.dart';\nint partUser() => 1;\n",
  ],
  's_ring1.dart': [
    "import 's_ring2.dart';\nclass R1 {\n  R2? r;\n}\n",
    "import 'package:dep/base.dart';\nclass R1 extends Base {}\n",
  ],
  's_ring2.dart': [
    "import 's_ring1.dart';\nclass R2 extends R1 {\n  int x() => 1;\n}\n",
    "import 's_ring1.dart';\nimport 'package:dep/iface.dart';\nabstract class R2 extends R1 implements Iface {}\n",
    'class R2 {}\n',
  ],
  's_ring_use.dart': [
    "import 's_ring1.dart';\nimport 's_ring2.dart';\nint ringUse(R2 r) => r.m();\nR1 up(R2 r) => r;\n",
    "import 's_ring2.dart';\nint ringUse(R2 r) => r.x();\n",
  ],
  's_clash.dart': [
    "import 'package:dep/clashed.dart';\nclass C2 extends Clashed {}\nint clash(C2 c) => c.m();\n",
    "import 'package:dep/clash.dart';\nint clash(Clash c) => c.m();\n",
  ],
  's_mixed.dart': [
    "import 'package:dep/mix.dart';\nint mixed(App v) => v.x();\n",
    "import 'package:dep/mix.dart';\nclass Ap2 extends App {\n  int x() => 2;\n}\n",
  ],
};

/// A declaration and the constant it is used in.
typedef ConstantShape = ({String declaration, String expression});

/// The places a constant's value may be written in, those of language 3.13
/// among them: `@` stands for an expression that throws or not, and `#` for
/// the type argument that decides it.
const List<ConstantShape> constantShapes = [
  (declaration: 'class const P() { final Object o = @; }', expression: 'P()'),
  (
    declaration: 'class const P.named() { final Object n = 1, o = @; }',
    expression: 'P.named()',
  ),
  (
    declaration:
        'class /* of */ const P<T>([final int n = 0]) {\n'
        '  this : assert(n == 0);\n'
        '  final List<Object> o = @;\n'
        '}',
    expression: 'P<int>()',
  ),
  (
    declaration:
        'abstract class const B() { final Object o = @; }\n'
        'class const P() extends B;',
    expression: 'P()',
  ),
  (declaration: 'class const P() { final o = @; }', expression: 'P()'),
  (
    declaration:
        'class const P([Object p = const <#>[]]) {\n'
        '  this : assert(p is List<K>);\n'
        '}',
    expression: 'P()',
  ),
  (
    declaration: 'class const P() { final Object o; this : o = @; }',
    expression: 'P()',
  ),
  (
    declaration: 'class P { const new(); final Object o = @; }',
    expression: 'P()',
  ),
  (
    declaration: 'class P { const P(); final Object o = @; }',
    expression: 'P()',
  ),
  (declaration: 'enum const P() { a; final Object o = @; }', expression: 'P.a'),
  (
    declaration: 'extension type const P(Object o) { const P.n() : o = @; }',
    expression: 'P.n()',
  ),
];

/// A library of [shape], whose constant throws when [type] is `I` and does
/// not when it is `K`.
String constantLibrary(ConstantShape shape, String type) =>
    '// @dart=3.13\n'
    'class I {}\n'
    'class K {}\n'
    '${shape.declaration.replaceAll('@', '(const <K>[] as List<#>)').replaceAll('#', type)}\n';

/// The files whose findings an edit of [shape]'s constant changes: those of
/// [constantUsers], or for a value of an enum, which is reported where it is
/// declared, that one.
Iterable<String> constantReports(ConstantShape shape) =>
    shape.declaration.startsWith('enum')
    ? const ['c.dart']
    : constantUsers(shape).keys;

/// Matches an error the analyzer reports in [file].
RegExp errorIn(String file) =>
    RegExp('error - .*\\b${RegExp.escape(file)}:.*const_eval_throws_exception');

/// Three libraries that each use the constant of [shape], in `c.dart`.
Map<String, String> constantUsers(ConstantShape shape) => {
  for (final user in ['a', 'd', 'e'])
    '$user.dart':
        "import 'c.dart';\nconst Object $user = ${shape.expression};\n",
};

/// [files] and two copies of each library among them.
///
/// The analyzer keeps what it works out of a dependency, such as the value of
/// a constant, so only the first library that uses it asks for all of what it
/// is made from. An error in what the others ask for shows with several only.
Map<String, String> severalUsers(Map<String, String> files) => {
  for (final MapEntry(key: name, value: text) in files.entries) ...{
    name: text,
    if (!text.contains(RegExp('^part ', multiLine: true)))
      for (final n in [2, 3]) name.replaceFirst('.dart', '_$n.dart'): text,
  },
};

/// Classes `C` with a constant `C()` that fails, whose finding for another
/// file is at the offset the failing `[const <int>[]].length` has in theirs.
const misplacedClasses = [
  'class C { const C(); final Object o = [const <int>[]].length; }',
  'class const C() { final Object o = [const <int>[]].length; }',
  '''
class C { const C._(Object o); const C() : this._(const [const <int>[]].length); }''',
];

/// A library with [declaration], one of [misplacedClasses], [below] blank
/// lines from the top, and `user.dart`, which makes a `C()`.
///
/// With nothing above the class, the offset of what fails is on a line of the
/// user with an `// ignore:`, and the two pass.
Map<String, String> misplacedConstant(
  String declaration, {
  required int below,
}) {
  const code = 'const_eval_property_access';
  String library(int below) =>
      '// @dart=3.13\n'
      '// ignore_for_file: $code\n'
      '// ignore_for_file: const_constructor_with_field_initialized_by_non_const\n'
      '// ignore_for_file: invalid_constant\n'
      '${'\n' * below}$declaration\n';
  final int place = library(0).indexOf('[const');
  final user = StringBuffer("import 'c.dart';\nconst c = C();\n");
  while (user.length < place - 20) {
    user.write('//\n');
  }
  user
    ..write('int a = 1; // ignore: $code\n')
    ..write('//\n' * 100);
  return {'c.dart': library(below), 'user.dart': '$user'};
}
