/// Forms of declarations, an edit of each, and libraries that read them.
///
/// For the tests of every comparison that decides that work can be left out:
/// when a fresh run of a reader changes with an edit, what is compared must
/// have changed too. Nothing here knows what is compared, or which tool
/// reads the libraries.
library;

import 'dart:math' show Random;

/// A library before and after an edit of one [kind], in one [form].
final class DeclarationEdit {
  const DeclarationEdit(
    this.form,
    this.kind,
    this.before,
    this.after, {
    this.part,
    this.reader,
    this.readBy,
  });

  final String form;
  final String kind;
  final String before;
  final String after;

  /// The library's part, before and after. `NAME` in a text is the library's
  /// file name without its extension.
  final (String, String)? part;

  /// The one library that reads this one; null for those of [_readers].
  final String? reader;

  /// Which of [_readers] read this one; all that can when null.
  final Set<String>? readBy;

  /// The files of the library as [name], by file name.
  Map<String, String> files(String name, {required bool edited}) => {
    '$name.dart': (edited ? after : before).replaceAll('NAME', name),
    if (part case (final String before, final String after))
      '${name}_part.dart': (edited ? after : before).replaceAll('NAME', name),
  };

  /// Libraries that read this one, which is at [uri], by what they read of
  /// it: each names one declaration of it, and maybe a member.
  Map<String, String> readers(String uri) {
    final Set<String> names = {
      for (final Match m in RegExp(r'\w+').allMatches(before)) m[0]!,
    };
    return {
      if (reader case final String text)
        'its own': "import '$uri';\n$text"
      else
        for (final MapEntry(key: (what, needs), :value) in _readers.entries)
          if (names.containsAll(needs.split(' ')) &&
              (readBy?.contains(what) ?? true))
            what: "import 'help.dart';\nimport '$uri';\n$value\n",
    };
  }
}

/// What every library of a [DeclarationEdit] may import, as `help.dart`.
const declarationHelp = '''
class I {}
class K {}
class A { const A(Object? o); }
''';

/// Every form with every kind of edit that changes it, then the cases that are
/// one edit each.
List<DeclarationEdit> declarationEdits() => [
  for (final MapEntry(key: form, value: text) in _forms.entries)
    for (final MapEntry(key: kind, value: edit) in _edits.entries)
      if (edit(text) case (final String before, final String after)
          when before != after)
        DeclarationEdit(form, kind, before, after),
  ..._cases,
];

/// The part of [declarationEdits] for a test that runs with every change: all
/// edits of the forms that once were missed, read by what missed them, and
/// [drawn] of the others, always the same ones.
List<DeclarationEdit> fewDeclarationEdits({int drawn = 20}) {
  final Set<String> kept = {...formsWithMissedValue, ...formsWithMissedMove};
  final few = <DeclarationEdit>[];
  final others = <DeclarationEdit>[];
  for (final DeclarationEdit edit in declarationEdits()) {
    if (!kept.contains(edit.form)) {
      others.add(edit);
      continue;
    }
    few.add(
      DeclarationEdit(
        edit.form,
        edit.kind,
        edit.before,
        edit.after,
        part: edit.part,
        reader: edit.reader,
        readBy: _readersThatMissed,
      ),
    );
  }
  return [...few, ...(others..shuffle(Random(1))).take(drawn)];
}

/// The forms of which the analyzer's API signature leaves out an initializer
/// that a constant elsewhere is made of (#1719).
const formsWithMissedValue = {
  'class const P(), no constructor, field',
  'class const P(), no constructor, two fields',
  'class const P(), no constructor, late field',
  'class const P(), body, field',
  'class const P(), assert, field',
  'class const P.n(), no constructor, field',
  'class const P([int a = 0]), no constructor, field',
  'class const P([final int a = 0]), no constructor, field',
  'mixin class const P(), no constructor, field',
  'final class const P(), no constructor, field',
  'class const P<T>(), no constructor, field',
  'class /* c */ const P(), no constructor, field',
  'field reads a parameter',
  'abstract superclass',
  'sealed superclass',
  'generic field',
  'record',
  'part of an expression',
};

/// The forms with a constant that fails elsewhere, where the finding says at
/// which offset of this library (#1731).
const formsWithMissedMove = {
  'field reads a parameter',
  'part of an expression',
  'argument of a redirecting constructor',
  'below more lines',
};

/// What is read, the names it needs, and the text.
const _readers = {
  ('constant', 'P'): 'const z = P();',
  ('generic constant', 'P T'): 'const z = P<int>();',
  ('named constant', 'P n'): 'const z = P.n();',
  ('annotation', 'P'): '@P()\nclass Z {}',
  ('member', 'P o'): 'int z(P p) => p.o;',
  ('static member', 'P o'): 'const int z = P.o;',
  ('variable', 'o'): 'const int z = o;',
  ('call', 'P m'): 'void z(P p) => p.m(const <I>[]);',
  ('function', 'o'): 'void z() => o(const <I>[]);',
  ('argument', 'P'): 'final z = P(const <I>[]);',
  ('getter', 'P m'): 'int z(P p) => p.m;',
  ('subclass', 'P'): 'class Z extends P {\n  int o = 1;\n}',
  ('mixed in', 'M'): 'class Z with M {\n  const Z();\n}\nconst z = Z();',
  ('extension', 'M'): 'const int z = M.o;',
  ('enum value', 'P a'): 'const z = P.a;',
  ('cases', 'P a'): 'int z(P p) => switch (p) {\n  P.a => 1,\n};',
  ('second class', 'Q'): 'const z = Q();',
  ('type', 'T'): 'T z() => 1;',
};

/// Those of [_readers] that missed an edit of a form in [formsWithMissedValue]
/// or [formsWithMissedMove].
const _readersThatMissed = {
  'constant',
  'generic constant',
  'named constant',
  'annotation',
  'second class',
};

/// `@` is a constant expression, `#` the metadata that holds one.
final Map<String, String> _forms = {
  ..._whole,
  for (final head in _heads)
    for (final MapEntry(key: name, value: constructor) in _constructors.entries)
      for (final MapEntry(key: kind, value: member) in _members.entries)
        '$head, $name, $kind': '$head { $constructor $member }',
};

const _heads = [
  'class const P()',
  'class P',
  'class P()',
  'class const P.n()',
  'class const P([int a = 0])',
  'class const P([final int a = 0])',
  'mixin class const P()',
  'final class const P()',
  'class const P<T>()',
  'class /* c */ const P()',
];

const _constructors = {
  'no constructor': '',
  'constructor': 'const P();',
  'new': 'const new();',
  'factory': 'const factory P.f() = P;',
  'body': 'this;',
  'assert': 'this : assert(true);',
};

const _members = {
  'field': 'final Object o = @;',
  'untyped field': 'final o = @;',
  'two fields': 'final Object n = 1, o = @;',
  'static constant': 'static const Object o = @;',
  'static field': 'static final Object o = @;',
  'untyped static field': 'static final o = @;',
  'variable': 'Object o = @;',
  'late field': 'late final Object o = @;',
  'annotated field': '# final Object o = 1;',
  'default value': 'void m([Object a = @]) {}',
  'method body': 'Object m() => @;',
  'getter body': 'Object get m => @;',
  'annotated method': '# void m() {}',
};

const _whole = {
  'default': 'class const P([Object a = @]);',
  'default of a field': 'class const P([final Object a = @]);',
  'named default': 'class const P({final Object a = @});',
  'default of a variable': 'class P([var Object a = @]);',
  'default before a body': 'class const P([final Object a = @]) { }',
  'annotated parameter': 'class const P([# final Object? a]);',
  'field reads a parameter':
      'class const P([Object? a]) { final Object o = [a, @].length; }',
  'initializer': 'class const P() { final Object o; this : o = @; }',
  'initializer after an assert':
      'class const P([Object? q]) { final Object o; final Object n = 1; '
      'this : assert(q != 1), o = @; }',
  'initializer before a block': 'class P() { final Object o; this : o = @ {} }',
  'annotated body': 'class const P() { # this; }',
  'super argument':
      'class const S([final Object b = 0]); '
      'class const P() extends S { this : super(@); }',
  'super parameter':
      'class const S([final Object b = 0]); '
      'class const P([super.b = @]) extends S;',
  'block': 'class P() { this { print(@); } }',
  'new with an initializer': 'class P { final Object o; const new() : o = @; }',
  'new with a default': 'class P { final Object o; const new([this.o = @]); }',
  'new that redirects':
      'class P { final Object o; const new.n(this.o); '
      'const new() : this.n(@); }',
  'named new': 'class P { final Object o = @; const new n(); }',
  'enum default': 'enum const P([final Object a = @]) { a, b }',
  'enum argument': 'enum const P(final Object o) { a(@), b(1) }',
  'enum field, primary': 'enum const P() { a, b; final Object o = @; }',
  'enum field, not constant': 'enum P() { a, b; final Object o = @; }',
  'enum constant': 'enum P { a, b; static const Object o = @; }',
  'enum field': 'enum P { a, b; final Object o = @; }',
  'enum initializer': 'enum const P() { a, b; final Object o; this : o = @; }',
  'extension type default': 'extension type const P([Object a = @]);',
  'extension type constructor':
      'extension type const P(Object a) { const P.n() : a = @; }',
  'extension type constant':
      'extension type const P(Object a) { static const Object o = @; }',
  'mixin field': 'mixin M { final Object o = @; }',
  'mixin field below':
      'mixin M { final Object o = @; } class P with M { const P(); }',
  'mixin field below a primary constructor':
      'mixin M { final Object o = @; } class const P() with M;',
  'mixin constant': 'mixin M { static const Object o = @; }',
  'extension constant': 'extension M on int { static const Object o = @; }',
  'constant': 'const Object o = @;',
  'untyped constant': 'const o = @;',
  'final variable': 'final Object o = @;',
  'untyped final variable': 'final o = @;',
  'function': 'void o([Object a = @]) {}',
  'annotated function': '# void o() {}',
  'annotated typedef': '# typedef T = int;',
  'superclass': 'class S { final Object o = @; } class const P() extends S;',
  'constant superclass':
      'class S { final Object o = @; const S(); } class const P() extends S;',
  'mixin class':
      'mixin class S { final Object o = @; const S(); } '
      'class P = Object with S;',
  'abstract superclass':
      'abstract class const P() { final Object o = @; } '
      'class const Q() extends P;',
  'sealed superclass':
      'sealed class const P() { final Object o = @; } '
      'final class const Q() extends P;',
  'generic field': 'class const P<T>() { final List<Object> o = @; }',
  'record': 'class const P() { final (Object, int) o = (@, 1); }',
  'part of an expression': 'class const P() { final Object o = [@].length; }',
  'division by zero': 'class const P() { final int o = 1 ~/ 0; }',
  'failing superclass':
      'class S { final Object o = [@].length; const S(); } '
      'class const P() extends S;',
  'argument of a redirecting constructor':
      'class P { final Object o; const P.n(this.o); '
      'const P() : this.n([@].length); }',
};

/// Edits that are no change of one place of a form, each with the library that
/// may see it.
const _cases = [
  DeclarationEdit(
    'new function',
    'private names',
    '''
int f() => 1;
''',
    '''
int f() => 1;
int _g() => 2;
''',
    reader: '''
void main() {
  print(f());
}
''',
  ),
  DeclarationEdit(
    'new method',
    'private names',
    '''
class A {
  int f() => 1;
}
''',
    '''
class A {
  int f() => 1;
  int _g() => 2;
}
''',
    reader: '''
void main() {
  print(A().f());
}
''',
  ),
  DeclarationEdit(
    'new method extended',
    'private names',
    '''
class A {
  int f() => 1;
}
''',
    '''
class A {
  int f() => 1 + _g();
  int _g() => 2;
}
''',
    reader: '''
class B extends A {}
void main() {
  print(B().f());
}
''',
  ),
  DeclarationEdit(
    'new field extended',
    'private names',
    '''
class A {
  int f() => 1;
}
''',
    '''
class A {
  int f() => ++_n;
  int _n = 5;
}
''',
    reader: '''
class B extends A {
  final int own = 9;
}
void main() {
  print([B().f(), B().own]);
}
''',
  ),
  DeclarationEdit(
    'same private name in b',
    'private names',
    '''
class A {
  int f() => 1;
}
''',
    '''
class A {
  int f() => _g();
  int _g() => 2;
}
''',
    reader: '''
class B extends A {
  int _g() => 7;
  int h() => _g();
}
void main() {
  print([B().f(), B().h()]);
}
''',
  ),
  DeclarationEdit(
    'new private class',
    'private names',
    '''
int f() => 1;
''',
    '''
int f() => _C().v;
class _C {
  int v = 2;
}
''',
    reader: '''
void main() {
  print(f());
}
''',
  ),
  DeclarationEdit(
    'new private const',
    'private names',
    '''
const k = 1;
''',
    '''
const k = 1;
const _c = 2;
''',
    reader: '''
const z = k;
void main() {
  print(z);
}
''',
  ),
  DeclarationEdit(
    'new private extension',
    'private names',
    '''
int f() => 1;
''',
    '''
int f() => 1.x;
extension _X on int {
  int get x => 2;
}
''',
    reader: '''
extension Y on int {
  int get x => 5;
}
void main() {
  print([f(), 1.x]);
}
''',
  ),
  DeclarationEdit(
    'mock noSuchMethod',
    'private names',
    '''
class A {
  int f() => 1;
}
int call(A a) => 0;
''',
    '''
class A {
  int f() => 1;
  int _g() => 2;
}
int call(A a) => a._g();
''',
    reader: '''
class B implements A {
  @override
  dynamic noSuchMethod(Invocation i) => 42;
}
void main() {
  try {
    print(call(B()));
  } on NoSuchMethodError {
    print('NoSuchMethodError');
  }
}
''',
  ),
  DeclarationEdit(
    'implements no mock',
    'private names',
    '''
class A {
  int f() => 1;
}
int call(A a) => 0;
''',
    '''
class A {
  int f() => 1;
  int _g() => 2;
}
int call(A a) => a._g();
''',
    reader: '''
class B implements A {
  @override
  int f() => 3;
}
void main() {
  try {
    print(call(B()));
  } on NoSuchMethodError {
    print('NoSuchMethodError');
  }
}
''',
  ),
  DeclarationEdit(
    'abstract private method',
    'private names',
    '''
abstract class A {
  int f() => 1;
}
''',
    '''
abstract class A {
  int f() => _g();
  int _g();
}
''',
    reader: '''
class B extends A {}
void main() {
  try {
    print(B().f());
  } on NoSuchMethodError {
    print('NoSuchMethodError');
  }
}
''',
  ),
  DeclarationEdit(
    'default constructor gone',
    'private names',
    '''
class A {
  int f() => 1;
}
''',
    '''
class A {
  A._();
  int f() => 1;
}
''',
    reader: '''
void main() {
  print(A().f());
}
''',
  ),
  DeclarationEdit(
    'const constructor field',
    'private names',
    '''
class A {
  const A();
  int get v => 1;
}
''',
    '''
class A {
  const A();
  final int _v = 2;
  int get v => _v;
}
''',
    reader: '''
const z = A();
void main() {
  print(z.v);
}
''',
  ),
  DeclarationEdit(
    'inferred type',
    'private names',
    '''
int _f() => 1;
var x = _f();
''',
    '''
String _f() => '1';
var x = _f();
''',
    reader: '''
void main() {
  print(x + x);
}
''',
  ),
  DeclarationEdit(
    'private class returned',
    'private names',
    '''
class _C {}
_C make() => _C();
''',
    '''
class _C {
  @override
  int get hashCode => 4;
  @override
  bool operator ==(Object o) => true;
}
_C make() => _C();
''',
    reader: '''
void main() {
  print(make() == make());
}
''',
  ),
  DeclarationEdit(
    'private superclass member',
    'private names',
    '''
class _S {}
class A extends _S {}
''',
    '''
class _S {
  int extra = 3;
}
class A extends _S {}
''',
    reader: '''
extension E on A {
  int get extra => 1;
}
void main() {
  print(A().extra);
}
''',
  ),
  DeclarationEdit(
    'private typedef',
    'private names',
    '''
typedef _T = int;
abstract class A {
  static List<_T> make() => <_T>[];
}
''',
    '''
typedef _T = Object;
abstract class A {
  static List<_T> make() => <_T>[];
}
''',
    reader: '''
void main() {
  var l = A.make();
  l = [...l];
  print(l.runtimeType);
}
''',
  ),
  DeclarationEdit(
    'private named parameter',
    'private names',
    '''
class A {
  final int _x;
  A({required this._x});
  int get v => _x;
}
''',
    '''
class A {
  final int _y;
  A({required this._y});
  int get v => _y;
}
''',
    reader: '''
void main() {
  print(A(x: 1).v);
}
''',
  ),
  DeclarationEdit(
    'mixin new member',
    'private names',
    '''
mixin M {
  int f() => 1;
}
''',
    '''
mixin M {
  int f() => _g();
  int _g() => 2;
}
''',
    reader: '''
class B with M {}
void main() {
  print(B().f());
}
''',
  ),
  DeclarationEdit(
    'mixin new field',
    'private names',
    '''
mixin M {
  int f() => 1;
}
''',
    '''
mixin M {
  int _n = 5;
  int f() => ++_n;
}
''',
    reader: '''
class B with M {}
void main() {
  print(B().f());
}
''',
  ),
  DeclarationEdit(
    'mixin collision',
    'private names',
    '''
mixin M {
  int f() => 1;
}
mixin N {
  int _g() => 2;
  int h() => _g();
}
''',
    '''
mixin M {
  int f() => _g();
  int _g() => 1;
}
mixin N {
  int _g() => 2;
  int h() => _g();
}
''',
    reader: '''
class B with M, N {}
void main() {
  print([B().f(), B().h()]);
}
''',
  ),
  DeclarationEdit(
    'const of private const',
    'private names',
    '''
const _c = 1;
const k = _c;
''',
    '''
const _c = 2;
const k = _c;
''',
    reader: '''
const z = k;
void main() {
  print(z);
}
''',
  ),
  DeclarationEdit(
    'const of private class',
    'private names',
    '''
class _K {
  const _K();
  @override
  String toString() => 'K';
}
const Object k = _K();
''',
    r'''
class _K {
  const _K();
  final int _v = 3;
  @override
  String toString() => 'K$_v';
}
const Object k = _K();
''',
    reader: '''
const z = [k];
void main() {
  print(z);
}
''',
  ),
  DeclarationEdit(
    'default value',
    'private names',
    '''
const _d = 1;
class A {
  int f([int x = _d]) => x;
}
''',
    '''
const _d = 2;
class A {
  int f([int x = _d]) => x;
}
''',
    reader: '''
class B extends A {
  @override
  int f([int x]);
}
void main() {
  print(A().f());
}
''',
  ),
  DeclarationEdit(
    'sealed private subclass',
    'private names',
    '''
sealed class S {}
class P extends S {}
S make() => P();
''',
    '''
sealed class S {}
class P extends S {}
class _Q extends S {}
S make() => _Q();
''',
    reader: '''
int f(S s) => switch (s) {
  P() => 1,
};
void main() {
  print(f(make()));
}
''',
  ),
  DeclarationEdit(
    'enum private value',
    'private names',
    '''
enum E { a, b }
E last() => E.b;
''',
    '''
enum E { a, b, _c }
E last() => E._c;
''',
    reader: '''
int f(E e) => switch (e) {
  E.a => 1,
  E.b => 2,
};
void main() {
  print(f(last()));
}
''',
  ),
  DeclarationEdit(
    'extension type representation name',
    'private names',
    '''
extension type E._(int _i) {
  E.of(int n) : this._(n);
  int get v => _i;
}
''',
    '''
extension type E._(int _j) {
  E.of(int n) : this._(n);
  int get v => _j;
}
''',
    reader: '''
void main() {
  print(E.of(3).v);
}
''',
  ),
  DeclarationEdit(
    'extension type private member',
    'private names',
    '''
extension type E(int i) {
  int get v => i;
}
''',
    '''
extension type E(int i) {
  int get v => _w;
  int get _w => i + 1;
}
''',
    reader: '''
void main() {
  print(E(3).v);
}
''',
  ),
  DeclarationEdit(
    'beside a part',
    'private names',
    '''
part 'NAME_part.dart';
int f() => 1;
''',
    '''
part 'NAME_part.dart';
int f() => 1;
int _h() => 3;
''',
    reader: '''
void main() {
  print(f() + g());
}
''',
    part: (
      '''
part of 'NAME.dart';
int g() => 2;
''',
      '''
part of 'NAME.dart';
int g() => 2;
''',
    ),
  ),
  DeclarationEdit(
    'in a part',
    'private names',
    '''
part 'NAME_part.dart';
int f() => 1;
''',
    '''
part 'NAME_part.dart';
int f() => 1;
''',
    reader: '''
void main() {
  print(f() + g());
}
''',
    part: (
      '''
part of 'NAME.dart';
int g() => 2;
''',
      '''
part of 'NAME.dart';
int g() => 2;
int _h() => 3;
''',
    ),
  ),
  DeclarationEdit(
    'ffi struct size',
    'private names',
    '''
import 'dart:ffi';
final class S extends Struct {
  @Int32()
  external int x;
}
''',
    '''
import 'dart:ffi';
final class S extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int _pad;
}
''',
    reader: '''
import 'dart:ffi';
void main() {
  print(sizeOf<S>());
}
''',
  ),
  DeclarationEdit(
    'printed type name',
    'private names',
    '''
class _C {}
Object make() => _C();
''',
    '''
class _D {}
Object make() => _D();
''',
    reader: '''
void main() {
  print(make());
}
''',
  ),
  DeclarationEdit(
    'mixin field and const class',
    'private names',
    '''
mixin M {
  int f() => 1;
}
''',
    '''
mixin M {
  int _n = 5;
  int f() => _n;
}
''',
    reader: '''
class B with M {
  const B();
}
void main() {
  print(const B().f());
}
''',
  ),
  DeclarationEdit(
    'const private tearoff',
    'private names',
    '''
int _f() => 1;
const k = _f;
''',
    '''
int _f() => 2;
String _g() => 'two';
const k = _g;
''',
    reader: '''
const z = k;
void main() {
  print(z());
}
''',
  ),
  DeclarationEdit(
    'annotation private const',
    'private names',
    '''
const _m = 1;
@_m
int f() => 1;
''',
    '''
const _m = 2;
@_m
int f() => 1;
''',
    reader: '''
void main() {
  print(f());
}
''',
  ),
  DeclarationEdit(
    'body only control',
    'private names',
    '''
int f() => _g();
int _g() => 1;
''',
    '''
int f() => _g();
int _g() => 2;
''',
    reader: '''
void main() {
  print(f());
}
''',
  ),
  DeclarationEdit(
    'unused private const class',
    'private names',
    '''
int f() => 1;
''',
    '''
int f() => const _C(2).v;
class _C {
  final int v;
  const _C(this.v);
}
''',
    reader: '''
void main() {
  print(f());
}
''',
  ),
  DeclarationEdit(
    'ffi nested struct',
    'private names',
    '''
import 'dart:ffi';
final class S extends Struct {
  @Int32()
  external int x;
}
''',
    '''
import 'dart:ffi';
final class S extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int _pad;
}
''',
    reader: '''
import 'dart:ffi';
final class T extends Struct {
  external S s;
  @Int32()
  external int y;
}
void main() {
  print(sizeOf<T>());
}
''',
  ),
  DeclarationEdit(
    'body more lines control',
    'private names',
    '''
int f() => 1;
''',
    '''
int f() {
  final int x = 2;
  return x;
}
''',
    reader: '''
void main() {
  print(f());
}
''',
  ),
  DeclarationEdit(
    'private class in use',
    'private names',
    '''
class _C {}
int f() => 1;
int g() => 1;
''',
    '''
class _C {
  int _x = 1;
  int v() => _x;
}
int f() => _C().v();
int g() => 1;
''',
    reader: '''
void main() {
  print(f());
}
''',
  ),
  DeclarationEdit(
    'state like class',
    'private names',
    '''
abstract class Base<T> {}
class W {
  Base<W> make() => _S();
}
class _S extends Base<W> {}
''',
    '''
abstract class Base<T> {}
class W {
  Base<W> make() => _S();
}
class _S extends Base<W> {
  int _n = 0;
  void _tap() => _n++;
}
''',
    reader: '''
void main() {
  print(W().make() is Base);
}
''',
  ),
  // The place told for the finding of the reader leaves the ignored line.
  DeclarationEdit(
    'below more lines',
    'moved',
    '''
// --------------------------------------------------------
class const P() { final Object o = [1].length; }
''',
    '''
// --------------------------------------------------------
// --------------------------------------------------------
// --------------------------------------------------------
// --------------------------------------------------------
class const P() { final Object o = [1].length; }
''',
    reader: '''
// ignore: const_eval_property_access
const z = P(); // --------------------------------------------------------------
// --------------------------------------------------------
// --------------------------------------------------------
// --------------------------------------------------------
// --------------------------------------------------------
''',
  ),
  DeclarationEdit(
    'body vanishes',
    'body or none',
    '''
abstract class A { int f() { return 1; } }
''',
    '''
abstract class A { int f(); }
''',
    reader: '''
class B extends A {}
''',
  ),
  DeclarationEdit(
    'body appears',
    'body or none',
    '''
abstract class A { int f(); }
''',
    '''
abstract class A { int f() { return 1; } }
''',
    reader: '''
class B extends A {}
''',
  ),
  DeclarationEdit(
    'getter body vanishes',
    'body or none',
    '''
abstract class A { int get f => 1; }
''',
    '''
abstract class A { int get f; }
''',
    reader: '''
class B extends A {}
''',
  ),
  DeclarationEdit(
    'mixin body vanishes',
    'body or none',
    '''
mixin A { int f() { return 1; } }
''',
    '''
mixin A { int f(); }
''',
    reader: '''
class B with A {}
''',
  ),
  DeclarationEdit(
    'field becomes abstract',
    'body or none',
    '''
abstract class A { int f = 1; }
''',
    '''
abstract class A { abstract int f; }
''',
    reader: '''
class B extends A {}
''',
  ),
];

/// The two texts of an edit, of a form's text.
const Map<String, (String, String) Function(String)> _edits = {
  'value': _value,
  'type': _type,
  'declared type': _declaredType,
  'name': _name,
  'order': _order,
  'language version': _language,
  'body': _body,
  'comment': _comment,
  'moved': _moved,
};

/// A constant that has no value before the edit, and the same static type.
(String, String) _value(String form) => (
  _library(form, constant: '(const <K>[] as List<I>)'),
  _library(form, constant: '(const <I>[] as List<I>)'),
);

(String, String) _type(String form) =>
    (_library(form, constant: 'const <K>[]'), _library(form));

(String, String) _declaredType(String form) =>
    (_library(form), _library(form.replaceAll('Object ', 'Object? ')));

(String, String) _name(String form) =>
    (_library(form), _library(form.replaceAll(RegExp(r'\bo\b'), 'renamed')));

(String, String) _order(String form) =>
    (_library('$form\nconst first = 1;'), _library('const first = 1;\n$form'));

(String, String) _language(String form) =>
    (_library(form), '// @dart=3.6\n${_library(form)}');

(String, String) _body(String form) => (
  _library('$form\nint length(String s) {\n  return s.length;\n}'),
  _library('$form\nint length(String s) {\n  return s.length + 1;\n}'),
);

(String, String) _comment(String form) =>
    (_library('/// One.\n$form'), _library('/// Two.\n$form'));

(String, String) _moved(String form) => (_library(form), _library('\n\n$form'));

String _library(String form, {String constant = 'const <I>[]'}) =>
    "import 'help.dart';\n"
    '${form.replaceAll('#', '@A(@)').replaceAll(_place, constant)}\n';

/// An `@` that is no annotation.
final _place = RegExp('@(?!A)');
