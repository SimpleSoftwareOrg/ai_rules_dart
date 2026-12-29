/// An edit of each part of a declaration that the analyzer's syntax tree names,
/// such as `ClassDeclaration.sealedKeyword`.
library;

import 'declaration_edits.dart';

final List<DeclarationEdit> declarationPartEdits = [
  for (final MapEntry(key: form, value: (text, reader)) in _edits.entries)
    _edit(form, text, reader),
  for (final MapEntry(key: form, value: (text, reader)) in _ofParts.entries)
    _edit(form, text, reader, part: _part),
  for (final MapEntry(key: form, value: (part, reader)) in _inParts.entries)
    _edit(form, _withPart, reader, part: part),
];

DeclarationEdit _edit(
  String form,
  String library,
  String? reader, {
  String? part,
}) => DeclarationEdit(
  form,
  'part',
  _text(library, 1),
  _text(library, 2),
  part: part == null ? null : (_text(part, 1), _text(part, 2)),
  reader: reader,
);

String _text(String text, int which) =>
    '${text.replaceAllMapped(_edited, (m) => m[which]!)}\n';

final _edited = RegExp(r'~([^~|]*)\|([^~]*)~');

/// Edits of a library with [_part] as its part.
const Map<String, (String, String?)> _ofParts = {
  'part directive': ("~part 'NAME_part.dart';|~", 'int z() => f();'),
  'part uri': ("part '~NAME_part|gone~.dart';", 'int z() => f();'),
  'part metadata': ("~|@deprecated ~part 'NAME_part.dart';", null),
};
const _part = "part of 'NAME.dart'; int f() => 1;";

/// Edits of the part of [_withPart].
const Map<String, (String, String?)> _inParts = {
  'declaration in a part': (
    "part of 'NAME.dart'; ~int f() => 1|String f() => ''~;",
    'int z() => f();',
  ),
  'part of another': (
    "part of '~NAME|help~.dart'; int f() => 1;",
    'int z() => f();',
  ),
  'part of a library name': ('part of ~a|b~; int f() => 1;', 'int z() => f();'),
  'part of metadata': ("~|@deprecated ~part of 'NAME.dart';", null),
};
const _withPart = "library a; part 'NAME_part.dart';";

/// Each with a library that changes when it is read, if there is one. In a text,
/// `~before|after~` is what is edited.
const _edits = <String, (String, String?)>{
  'sealed': ('~|sealed ~class A {} class B extends A {}', 'A f() => A();'),
  'abstract': ('~|abstract ~class A {}', 'A f() => A();'),
  'final class': ('~|final ~class A {}', 'class Z extends A {}'),
  'base': ('~|base ~class A {}', 'class Z extends A {}'),
  'interface': ('~|interface ~class A {}', 'class Z extends A {}'),
  'mixin class': ('~mixin |~class A {}', 'class Z with A {}'),
  'extends': ('class S {} class A ~extends S |~{}', 'S f(A a) => a;'),
  'implements': ('class S {} class A ~implements S |~{}', 'S f(A a) => a;'),
  'with': ('mixin S {} class A ~with S |~{}', 'S f(A a) => a;'),
  'mixin on': ('class S {} mixin A ~on S |~{}', 'class Z with A {}'),
  'mixin implements': (
    'class S {} mixin A ~implements S |~{}',
    'S f(A a) => a;',
  ),
  'bound': ('class A<T~ extends num|~> {}', 'A<String>? f() => null;'),
  'type parameter count': ('class A<T~|, U~> {}', 'A<String>? f() => null;'),
  'function bound': ('void f<T~ extends num|~>(T t) {}', 'void z() => f("");'),
  'deprecated class': ('~|@deprecated ~class A {}', 'A? f() => null;'),
  'deprecated function': (
    '~|@Deprecated("x") ~void f() {}',
    'void z() => f();',
  ),
  'deprecated member': (
    'class A { ~|@deprecated ~void m() {} }',
    'void z(A a) => a.m();',
  ),
  'deprecated field': (
    'class A { ~|@deprecated ~int m = 1; }',
    'int z(A a) => a.m;',
  ),
  'deprecated enum value': ('enum A { ~|@deprecated ~a, b }', 'A z() => A.a;'),
  'deprecated parameter': (
    'void f({~|@deprecated ~int? a}) {}',
    'void z() => f(a: 1);',
  ),
  'deprecated constructor': (
    'class A { ~|@deprecated ~A(); }',
    'A z() => A();',
  ),
  'deprecated library': (
    '~|@deprecated ~library; class A {}',
    'A? z() => null;',
  ),
  'deprecated variable': ('~|@deprecated ~int v = 1;', 'int z() => v;'),
  'deprecated typedef': ('~|@deprecated ~typedef F = int;', 'F z() => 1;'),
  'deprecated extension': (
    '~|@deprecated ~extension E on int { int get q => 1; }',
    'int z() => E(1).q;',
  ),
  'inferred top variable': ('final v = ~1|""~;', 'int z() => v;'),
  'inferred through a call': (
    'final v = g(); ~int g() => 1|String g() => ""~;',
    'int z() => v;',
  ),
  'inferred static': (
    'class A { static final v = ~1|""~; }',
    'int z() => A.v;',
  ),
  'inferred field': ('class A { final v = ~1|""~; }', 'int z(A a) => a.v;'),
  'inferred late field': (
    'class A { late final v = ~1|""~; }',
    'int z(A a) => a.v;',
  ),
  'inferred override': (
    'class S { ~int|num~ get v => 1; } class A extends S { get v => 1; }',
    'int z(A a) => a.v;',
  ),
  'inferred record': ('final v = (1, ~a|b~: 1);', 'int z() => v.a;'),
  'inferred switch': (
    'final v = switch (1) { 1 => 1, _ => ~2|""~ };',
    'int z() => v;',
  ),
  'inferred dot shorthand': (
    'enum E { a, b } const E v = .~a|b~;',
    'const Map<Object, int> z = {v: 1, E.a: 2};',
  ),
  'export': (
    "import 'dart:math'; ~export 'dart:math'; |~final Random r = Random();",
    'Random z() => r;',
  ),
  'export show': (
    "export 'dart:math' show ~Random|Point~;",
    'Random? z() => null;',
  ),
  'export hide': (
    "export 'dart:math' hide ~Point|Random~;",
    'Random? z() => null;',
  ),
  'export of another': ("~export 'help.dart';|~", 'K? z() => null;'),
  'import show': (
    "import 'dart:math' show ~Random|Point~; Random? v;",
    'int z() => v!.nextFoo(1);',
  ),
  'required': ('void f({~|required ~int? a}) {}', 'void z() => f();'),
  'optional': ('void f(~int a|[int a = 1]~) {}', 'void z() => f();'),
  'named to positional': (
    'void f(~{int? a}|[int? a]~) {}',
    'void z() => f(a: 1);',
  ),
  'covariant': (
    'class A { void m(~covariant |~num a) {} }',
    'class Z extends A { @override void m(int a) {} }',
  ),
  'parameter type': ('void f(~int|String~ a) {}', 'void z() => f(1);'),
  'int default': ('void f([int a = ~1|2~]) {}', null),
  'return type': ('~int|num~ f() => 1;', 'int z() => f();'),
  'nullable field': ('class A { int~|?~ v = 1; }', 'int z(A a) => a.v;'),
  'static': ('class A { ~static |~int m() => 1; }', 'int z() => A.m();'),
  'final field': ('class A { ~|final ~int v = 1; }', 'void z(A a) => a.v = 2;'),
  'late': ('~late final int v|final int v = 1~;', 'void z() => v = 2;'),
  'getter to method': (
    'class A { int ~get m|m()~ => 1; }',
    'int z(A a) => a.m;',
  ),
  'setter gone': (
    'class A { int get m => 1; ~set m(int v) {} |~}',
    'void z(A a) => a.m = 1;',
  ),
  'setter type': (
    'class A { int get m => 1; set m(~int|Object~ v) {} }',
    'void z(A a) => a.m = "";',
  ),
  'operator': (
    'class A { int operator ~+|-~(int o) => 1; }',
    'int z(A a) => a + 1;',
  ),
  'operator ==': (
    'class A { const A(); ~|@override bool operator ==(Object o) => true; ~}',
    'const z = {A(): 1};',
  ),
  'const constructor': ('class A { ~const |~A(); }', 'const z = A();'),
  'factory redirect': (
    'class A { const factory A() = ~B|C~; const A._(); } class B extends A { const B() : super._(); } class C extends A { const C() : super._(); }',
    'const z = {A(): 1, B(): 2};',
  ),
  'initializing formal': (
    'class A { final ~num|int~ v; const A(this.v); }',
    'final z = A(1.5);',
  ),
  'assert': (
    'class A { const A(int a) : assert(a > ~0|1~); }',
    'const z = A(1);',
  ),
  'constant int': ('const v = ~1|2~;', 'const z = {v: 1, 1: 2};'),
  'constant string': ("const v = '~a|b~';", "const z = {v: 1, 'a': 2};"),
  'constant of a constant': (
    'const _w = ~1|2~; const v = _w;',
    'const z = {v: 1, 1: 2};',
  ),
  'enum value added': (
    'enum E { a~|, b~ }',
    'int z(E e) => switch (e) { E.a => 1 };',
  ),
  'sealed subclass added': (
    'sealed class S {} class A extends S {}~| class B extends S {}~',
    'int z(S s) => switch (s) { A() => 1 };',
  ),
  'enum mixin': ('mixin M {} enum E ~with M |~{ a }', 'M z() => E.a;'),
  'extension on': (
    'extension X on ~int|String~ { int get q => 1; }',
    'int z() => 1.q;',
  ),
  'extension member type': (
    'extension X on int { ~int|num~ get q => 1; }',
    'int z() => 1.q;',
  ),
  'extension unnamed': (
    'extension ~X |~on int { int get q => 1; }',
    'int z() => 1.q;',
  ),
  'extension type representation': (
    'extension type X(~int|String~ v) {}',
    'final z = X(1);',
  ),
  'extension type implements': (
    'extension type X(int v) ~implements int |~{}',
    'int z(X x) => x;',
  ),
  'typedef': ('typedef F = ~int|String~ Function();', 'int z(F f) => f();'),
  'old typedef': ('typedef ~int|String~ F();', 'int z(F f) => f();'),
  'record type': (
    '(int, {int ~a}) f() => (1, a|b}) f() => (1, b~: 1);',
    'int z() => f().a;',
  ),
  'record field type': (
    '(int, ~int) f() => (1, 1|String) f() => (1, ""~);',
    'int z() { final (a, b) = f(); return a + b; }',
  ),
  'pattern on a class': (
    'class A { int~|?~ get v => 1; }',
    'int z(A a) => switch (a) { A(:final int v) => v };',
  ),
  'function type': ('void Function(~int|{int a}~)? f;', 'void z() => f!(1);'),
  'primary constructor parameter': (
    'class A(final ~int|String~ v);',
    'int z(A a) => a.v;',
  ),
  'primary constructor not const': ('class ~const |~A();', 'const z = A();'),
  'primary constructor declaring': (
    'class A(~final |~int v);',
    'int z(A a) => a.v;',
  ),
  'primary constructor name': ('class A.~n|m~();', 'final z = A.n();'),
  'extension type const': (
    'extension type ~const |~X(int v);',
    'const z = X(1);',
  ),
  'dot shorthand target': (
    'class A { static ~A get d => A()|int get d => 1~; }',
    'A z() => .d;',
  ),
  'dot shorthand constructor': (
    'class A { const A.~d|e~(); }',
    'const A z = .d();',
  ),
  'wildcard parameter': (
    'void f({int? a}) {} void g(int _~, int _|~) {}',
    'void z() => g(1, 2);',
  ),
  'private named parameter': (
    'class A({~required final int|final int?~ _v});',
    'final z = A();',
  ),
  'external': ('external ~int|String~ f();', 'int z() => f();'),
  'noSuchMethod': (
    'class A {~ dynamic noSuchMethod(Invocation i) => 1; |~}',
    'abstract class I2 { int q(); } class Z extends A implements I2 {}',
  ),
  'super invoked in a mixin': (
    'class S { void m() {} } mixin A on S { void m() {~ super.m(); |~} }',
    'abstract class T implements S { void m(); } class Z extends T with A {}',
  ),
  'new name shadows': ('int g() => 1;~| int get K2 => 1;~', 'int z() => K2;'),
  'part added declaration': (
    'int g() => 1;~| int h() => 1;~',
    'int z() => h();',
  ),
  'late no initializer': ('late ~|final ~int v;', null),
  'async': ('f() ~async |~=> 1;', null),
  'generic method': (
    'T f<T>(~T t) => t|Object t) => t as T~;',
    'int z() => f(1).isEven ? 1 : f("");',
  ),
  'annotation argument': (
    '@Deprecated("~one|two~") void f() {}',
    'void z() => f();',
  ),
  'class body': ('class const A()~ {}|;~', null),
  'class name part': ('class ~A|const A()~ {}', 'const z = A();'),
  'alias metadata': (
    'mixin M {} ~|@deprecated ~class A = Object with M;',
    'A? z() => null;',
  ),
  'alias abstract': (
    'mixin M {} ~|abstract ~class A = Object with M;',
    'A z() => A();',
  ),
  'alias sealed': (
    'mixin M {} ~|sealed ~class A = Object with M;',
    'A z() => A();',
  ),
  'alias base': (
    'mixin M {} ~|base ~class A = Object with M;',
    'class Z extends A {}',
  ),
  'alias interface': (
    'mixin M {} ~|interface ~class A = Object with M;',
    'class Z extends A {}',
  ),
  'alias final': (
    'mixin M {} ~|final ~class A = Object with M;',
    'class Z extends A {}',
  ),
  'alias mixin': (
    'mixin M {} ~|mixin ~class A = Object with M;',
    'class Z with A {}',
  ),
  'alias name': ('mixin M {} class ~A|B~ = Object with M;', 'A? z() => null;'),
  'alias type parameters': (
    'mixin M {} class A~|<T>~ = Object with M;',
    'A<int>? z() => null;',
  ),
  'alias superclass': (
    'mixin M {} class S {} class A = ~Object|S~ with M;',
    'S z(A a) => a;',
  ),
  'alias mixins': (
    'mixin M {} mixin N {} class A = Object with ~M|N~;',
    'N z(A a) => a;',
  ),
  'alias implements': (
    'mixin M {} class I {} class A = Object with M~| implements I~;',
    'I z(A a) => a;',
  ),
  'constructor external': ('class A { ~|external ~A(); }', null),
  'constructor factory': (
    'class A { ~|factory ~A() { throw 1; } }',
    'class Z extends A {}',
  ),
  'constructor new': ('class A { ~A|new~(); }', null),
  'constructor name': ('class A { A~|.n~(); }', 'final z = A.n();'),
  'constructor parameters': ('class A { A(~|int a~); }', 'final z = A(1);'),
  'constructor initializers': (
    'class S { const S(); const S.n(); } class A extends S { const A()~| : super.n()~; }',
    null,
  ),
  'constructor body': ('class A { A()~;| {}~ }', null),
  'constructor parameter metadata': (
    'class A { A({~|@deprecated ~int? a}); }',
    'final z = A(a: 1);',
  ),
  'field initializer this': (
    'class A { final int v; const A() : ~|this.~v = 1; }',
    null,
  ),
  'field initializer name': (
    'class A { final int? v, w; const A() : v = 1, ~w|v~ = 2; const A.b() : v = 1, w = 2; }',
    'const z = {A(): 1, A.b(): 2};',
  ),
  'field initializer value': (
    'class A { final int v; const A() : v = ~1|2~; const A.b() : v = 2; }',
    'const z = {A(): 1, A.b(): 2};',
  ),
  'redirecting factory selector': (
    'class A { const factory A() = B<int>~|.n~; const A._(); } class B<T> extends A { final int v; const B() : v = 1, super._(); const B.m() : v = 2, super._(); const B.n() : v = 3, super._(); }',
    'const z = {A(): 1, B<int>(): 2};',
  ),
  'redirecting factory selector name': (
    'class A { const factory A() = B<int>.~m|n~; const A._(); } class B<T> extends A { final int v; const B() : v = 1, super._(); const B.m() : v = 2, super._(); const B.n() : v = 3, super._(); }',
    'const z = {A(): 1, B<int>.m(): 2};',
  ),
  'redirecting factory type arguments': (
    'class A { const factory A() = B<~int|num~>; const A._(); } class B<T> extends A { const B() : super._(); }',
    'const z = {A(): 1, B<int>(): 2};',
  ),
  'enum argument types': (
    'enum E<T> { a<~int|num~>(); const E(); }',
    'E<int> z() => E.a;',
  ),
  'enum argument constructor': (
    'enum E { a.~n|m~(), b; const E() : v = 1; const E.n() : v = 2; const E.m() : v = 3; final int v; }',
    null,
  ),
  'enum argument value': (
    'enum E { a(~1|0~); const E(int v) : assert(v > 0); }',
    null,
  ),
  'enum arguments': (
    'enum E { a(~|2~); const E([int v = 1]) : w = v; final int w; }',
    null,
  ),
  'enum metadata': ('~|@deprecated ~enum E { a }', 'E? z() => null;'),
  'enum name': ('enum ~E|F~ { a }', 'E? z() => null;'),
  'enum type parameters': ('enum E~|<T>~ { a }', 'E<int>? z() => null;'),
  'enum implements': (
    'class I {} enum E ~|implements I ~{ a }',
    'I z() => E.a;',
  ),
  'enum members': (
    'enum E { a; int m() => 1; ~|int n() => 1; ~}',
    'int z() => E.a.n();',
  ),
  'export uri': ("export 'dart:~math|async~';", 'Random? z() => null;'),
  'export configuration': (
    "export 'dart:math'~| if (dart.library.io) 'dart:async'~;",
    null,
  ),
  'export configuration name': (
    "export 'dart:math' if (dart.library.~nothing|io~) 'dart:async';",
    null,
  ),
  'export configuration value': (
    "export 'dart:math' if (dart.library.io == '~no|true~') 'dart:async';",
    null,
  ),
  'export configuration uri': (
    "export 'dart:math' if (dart.library.io) 'dart:~async|convert~';",
    null,
  ),
  'export combinators': (
    "export 'dart:math'~| show Point~;",
    'Random? z() => null;',
  ),
  'export metadata': ("~|@deprecated ~export 'dart:math';", null),
  'import uri': ("import 'dart:~math|async~'; final v = pi;", null),
  'import configuration': (
    "import 'dart:math'~| if (dart.library.io) 'dart:async'~; final v = pi;",
    null,
  ),
  'import deferred': (
    "import 'dart:math' ~|deferred ~as a; const v = a.pi;",
    null,
  ),
  'import as': ("import 'dart:math'~| as a~; final v = pi;", null),
  'import combinators': ("import 'dart:math'~| hide pi~; final v = pi;", null),
  'import metadata': ("~|@deprecated ~import 'dart:math'; final v = pi;", null),
  'library name': ('library ~a|b~; int v = 1;', null),
  'extension type parameters': (
    'extension X~|<T>~ on List { int get q => 1; }',
    'int z() => X<int>([]).q;',
  ),
  'extension members': (
    'extension X on int { int get q => 1; ~|int get r => 1; ~}',
    'int z() => 1.r;',
  ),
  'extension type metadata': (
    '~|@deprecated ~extension type X(int v) {}',
    'X? z() => null;',
  ),
  'extension type name': ('extension type ~X|Y~(int v) {}', 'X? z() => null;'),
  'extension type body': ('extension type X(int v)~ {}|;~', null),
  'extension type members': (
    'extension type X(int v) { int get q => 1; ~|int get r => 1; ~}',
    'int z(X x) => x.r;',
  ),
  'field external': ('class A { ~|external ~int? v; }', null),
  'field static': ('class A { ~|static ~int? v; }', 'int? z(A a) => a.v;'),
  'field abstract': (
    'abstract class A { ~|abstract ~int? v; }',
    'class Z extends A {}',
  ),
  'field covariant': (
    'class A { ~|covariant ~num? v; }',
    'class Z extends A { int? v; }',
  ),
  'field type': ('class A { ~num|int~? v; }', 'int? z(A a) => a.v;'),
  'field without a type': ('class A { ~int|var~ v = 1; }', null),
  'field name': ('class A { int? ~v|w~; }', 'int? z(A a) => a.v;'),
  'field late': ('class A { ~|late ~final int v = 1; const A(); }', null),
  'second field': ('class A { int? v~|, w~; }', 'int? z(A a) => a.w;'),
  'field formal required': (
    'class A { int? v; A({~|required ~this.v}); }',
    'final z = A();',
  ),
  'field formal covariant': (
    'class A { int? v; A(~|covariant ~this.v); }',
    null,
  ),
  'field formal final': ('class A { int? v; A(~|final ~this.v); }', null),
  'field formal type': (
    'class A { num? v; A(~|int ~this.v); }',
    'final z = A(1.5);',
  ),
  'field formal name': (
    'class A { int? v; num? w; A(this.~v|w~); }',
    'final z = A(1.5);',
  ),
  'field formal function': (
    'class A { Function? v; A(~this.v|void this.v(int a)~); }',
    'final z = A(() {});',
  ),
  'field formal default': (
    'class A { final int v; const A([this.v = ~1|2~]); const A.b() : v = 2; }',
    'const z = {A(): 1, A.b(): 2};',
  ),
  'field formal without a default': (
    'class A { final int? v; const A([this.v~| = 2~]); const A.b() : v = 2; }',
    'const z = {A(): 1, A.b(): 2};',
  ),
  'field formal metadata': (
    'class A { int? v; A({~|@deprecated ~this.v}); }',
    'final z = A(v: 1);',
  ),
  'super formal required': (
    'class S { S({int? v}); } class A extends S { A({~|required ~super.v}); }',
    'final z = A();',
  ),
  'super formal covariant': (
    'class S { S({int? v}); } class A extends S { A({~|covariant ~super.v}); }',
    null,
  ),
  'super formal final': (
    'class S { S({int? v}); } class A extends S { A({~|final ~super.v}); }',
    null,
  ),
  'super formal type': (
    'class S { S({num? v}); } class A extends S { A({~|int? ~super.v}); }',
    'final z = A(v: 1.5);',
  ),
  'super formal name': (
    'class S { S({int? v, num? w}); } class A extends S { A({super.~v|w~}); }',
    'final z = A(v: 1);',
  ),
  'super formal function': (
    'class S { S({Function? v}); } class A extends S { A({~super.v|void super.v(int a)?~}); }',
    'final z = A(v: () {});',
  ),
  'super formal default': (
    'class S { final int v; const S([this.v = 1]); } class A extends S { const A([super.v = ~1|2~]); const A.b() : super(2); }',
    'const z = {A(): 1, A.b(): 2};',
  ),
  'super formal metadata': (
    'class S { S({int? v}); } class A extends S { A({~|@deprecated ~super.v}); }',
    'final z = A(v: 1);',
  ),
  'super constructor name': (
    'class S { final int v; const S() : v = 1; const S.n() : v = 2; } class A extends S { const A() : super~|.n~(); const A.b() : super.n(); }',
    'const z = {A(): 1, A.b(): 2};',
  ),
  'super constructor argument': (
    'class S { final int v; const S(this.v); } class A extends S { const A() : super(~1|2~); const A.b() : super(2); }',
    'const z = {A(): 1, A.b(): 2};',
  ),
  'redirecting constructor name': (
    'class A { final int v; const A() : this.~m|n~(); const A.m() : v = 1; const A.n() : v = 2; }',
    'const z = {A(): 1, A.n(): 2};',
  ),
  'redirecting constructor argument': (
    'class A { final int v; const A() : this.m(~1|2~); const A.m(this.v); }',
    'const z = {A(): 1, A.m(2): 2};',
  ),
  'assert message': (
    "class A { const A(int a) : assert(a > 1~|, 'no'~); }",
    null,
  ),
  'primary body metadata': (
    'class const A(int a) { ~|@deprecated ~this : assert(a > 1); }',
    null,
  ),
  'primary body initializers': (
    'class const A(int a) { this~| : assert(a > 1)~; }',
    'const z = A(1);',
  ),
  'primary body': ('class A(int a) { this~;| {}~ }', null),
  'primary type parameters': ('class A~|<T>~() {}', 'A<int>? z() => null;'),
  'primary parameters': ('class A(~|int a~) {}', 'final z = A(1);'),
  'primary class name': ('class ~A|B~() {}', 'A? z() => null;'),
  'primary constructor named': ('class A~|.n~() {}', 'final z = A.n();'),
  'function external': ('~external |~int g();', null),
  'function setter': ('void ~|set ~g(int v) {}', 'void z() => g(1);'),
  'function name': ('int ~f|g~() => 1;', 'int z() => f();'),
  'function without a return type': ('~|int ~f() => 1;', 'String z() => f();'),
  'function type parameters': ('void f~|<T>~() {}', 'void z() => f<int>();'),
  'function parameter added': (
    'void f(int a~|, int b~) {}',
    'void z() => f(1, 2);',
  ),
  'function parameter name': (
    'void f({int? ~a|b~}) {}',
    'void z() => f(a: 1);',
  ),
  'function parameter without a type': (
    'void f(~int |~a) {}',
    "void z() => f('');",
  ),
  'function parameter required': (
    'void f({~|required ~int? a}) {}',
    'void z() => f();',
  ),
  'function parameter final': ('void f(~|final ~int a) {}', null),
  'function parameter function': (
    'void f(int a(~|int b~)) {}',
    'void z() => f(() => 1);',
  ),
  'function parameter function nullable': (
    'void f(int a()~|?~) {}',
    'void z() => f(null);',
  ),
  'function parameter function types': (
    'void f(int a~|<T>~()) {}',
    'void z() => f(() => 1);',
  ),
  'function parameter function suffix': (
    'void f(int a~|()~) {}',
    'void z() => f(1);',
  ),
  'function parameter default': ('void f([int? a~| = 1~]) {}', null),
  'function parameter metadata': (
    'void f({~|@deprecated ~int? a}) {}',
    'void z() => f(a: 1);',
  ),
  'function async': ('dynamic f() ~|async ~{ return 1; }', null),
  'function generator': ('dynamic f() async~|*~ {}', null),
  'old typedef metadata': (
    '~|@deprecated ~typedef int F();',
    'F? z() => null;',
  ),
  'old typedef return type': (
    'typedef ~int |~F();',
    'int z(F f) { String s = f(); return s.length; }',
  ),
  'old typedef name': ('typedef int ~F|G~();', 'F? z() => null;'),
  'old typedef type parameters': (
    'typedef int F~|<T>~();',
    'F<int>? z() => null;',
  ),
  'old typedef parameters': ('typedef int F(~|int a~);', 'int z(F f) => f();'),
  'typedef name': ('typedef ~F|G~ = int;', 'F? z() => null;'),
  'typedef type parameters': ('typedef F~|<T>~ = int;', 'F<int>? z() => null;'),
  'function type return type': (
    '~int |~Function()? f;',
    'int z() { String s = f!(); return s.length; }',
  ),
  'function type type parameters': (
    'int Function~|<T>~()? f;',
    'int z() => f!<int>();',
  ),
  'function type parameter': ('int Function(~|int~)? f;', 'int z() => f!();'),
  'function type nullable': (
    'int Function()~|?~ f() => () => 1;',
    'int z() => f()();',
  ),
  'method external': (
    'abstract class A { ~|external ~int m(); }',
    'class Z extends A {}',
  ),
  'method without a return type': (
    'class A { ~|int ~m() => 1; }',
    'String z(A a) => a.m();',
  ),
  'method name': ('class A { int ~m|n~() => 1; }', 'int z(A a) => a.m();'),
  'method type parameters': (
    'class A { int m~|<T>~() => 1; }',
    'int z(A a) => a.m<int>();',
  ),
  'method parameters': (
    'class A { int m(~|int b~) => 1; }',
    'int z(A a) => a.m(1);',
  ),
  'method body': (
    'abstract class A { int m()~;| { return 1; }~ }',
    'class Z extends A {}',
  ),
  'method operator': (
    'class A { int ~call|operator +~(int o) => 1; }',
    'int z(A a) => a + 1;',
  ),
  'mixin metadata': ('~|@deprecated ~mixin A {}', 'A? z() => null;'),
  'mixin base': ('~|base ~mixin A {}', 'class Z with A {}'),
  'mixin name': ('mixin ~A|B~ {}', 'A? z() => null;'),
  'mixin type parameters': ('mixin A~|<T>~ {}', 'A<int>? z() => null;'),
  'mixin members': ('mixin A {~| int m() => 1; ~}', 'int z(A a) => a.m();'),
  'mixin on another': (
    'class S {} class T {} mixin A on ~S|T~ {}',
    'class Z extends S with A {}',
  ),
  'mixin on one more': (
    'class S {} class T {} mixin A on S~|, T~ {}',
    'class Z extends S with A {}',
  ),
  'superclass': (
    'class S {} class T {} class A extends ~S|T~ {}',
    'S z(A a) => a;',
  ),
  'mixed in': ('mixin S {} mixin T {} class A with ~S|T~ {}', 'S z(A a) => a;'),
  'implemented': (
    'class S {} class T {} class A implements ~S|T~ {}',
    'S z(A a) => a;',
  ),
  'type prefix': (
    "import 'help.dart' as h; class K {} ~|h.~K? v;",
    'K? z() => v;',
  ),
  'type prefix name': (
    "import 'help.dart' as h; import 'dart:core' as c; ~h|c~.K? v;",
    'int z() => v!.length;',
  ),
  'type arguments': ('List<~int|num~>? v;', 'List<int>? z() => v;'),
  'type without arguments': ('List~|<num>~? v;', 'List<int>? z() => v;'),
  'record type nullable': ('(int, int)~|?~ v = (1, 1);', r'int z() => v.$1;'),
  'record type positional': ('(int, int~|, int~)? v;', r'int z() => v!.$3;'),
  'record type named': ('(int, {int a~|, int b~})? v;', 'int z() => v!.b;'),
  'record type without named': (
    '(int, int~|, {int a}~)? v;',
    'int z() => v!.a;',
  ),
  'record type positional type': ('(int, ~num|int~)? v;', r'int z() => v!.$2;'),
  'record type positional name': ('(int a, int ~b|c~)? v;', null),
  'record type positional metadata': ('(int, ~|@deprecated ~int)? v;', null),
  'record type named type': ('(int, {~num|int~ a})? v;', 'int z() => v!.a;'),
  'record type named name': ('(int, {int ~a|b~})? v;', 'int z() => v!.a;'),
  'record type named metadata': ('(int, {~|@deprecated ~int a})? v;', null),
  'getter external': ('~external |~int get g;', null),
  'getter without a return type': ('~|int ~get g => 1;', 'String z() => g;'),
  'getter name': ('int get ~g|h~ => 1;', 'int z() => g;'),
  'getter async': ('dynamic get g ~|async ~{ return 1; }', null),
  'variable external': ('~|external ~int? v;', null),
  'variable type': ('~num|int~? v;', 'int? z() => v;'),
  'variable name': ('int? ~v|w~;', 'int? z() => v;'),
  'variable without a type': ('~num|final~ v = 1;', 'int z() => v;'),
  'variable without a value': ('int? v~| = 1~;', null),
  'second variable': ('int? v~|, w~;', 'int? z() => w;'),
  'type parameter name': ('class A<~T|U~> {}', null),
  'type parameter metadata': ('class A<~|@deprecated ~T> {}', null),
  'type parameter bound type': (
    'class A<T extends ~num|int~> {}',
    'A<num>? z() => null;',
  ),
  'enum value name': ('enum E { ~a|b~ }', 'E z() => E.a;'),
  'deprecated getter': ('~|@deprecated ~int get v => 1;', 'int z() => v;'),
  'redirecting factory prefix': (
    "import 'NAME.dart' as s; class A { A._(); factory A() = ~|s.~B; } class B extends A { B() : super._(); }",
    null,
  ),
};
