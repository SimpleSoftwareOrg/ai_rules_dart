/// Small programs with one or a few edits, each of them a way in which a
/// library could be missed.
library;

/// The files that change; null deletes one.
typedef Edit = Map<String, String?>;

/// A program, by the names of its files without `.dart`, and edits to it. A
/// file is in the package `app`, and in `core` if its name begins with `core/`.
///
/// A program without `main` gets one that imports every file without a
/// `part of`.
class Case {
  const Case(
    this.name,
    this.files,
    this.edits, {
    this.rules = const {},
    this.reject = const {},
    this.restart = const {},
    this.fromKernel = false,
    this.open,
  });

  final String name;
  final Map<String, String> files;
  final List<Edit> edits;

  /// The rules of the compiler that this case needs: without one of them the
  /// two compilers differ.
  final Set<String> rules;

  /// The edits, by their place, that the app rejects or starts again with.
  final Set<int> reject;
  final Set<int> restart;
  final bool fromKernel;

  /// Why the reload compiler does not pass it yet, or null when it has to.
  final String? open;

  /// The files of every step by path: the first program, and one per edit.
  List<Map<String, String>> get steps {
    var now = <String, String?>{...files};
    final List<Map<String, String>> steps = [_paths(now)];
    for (final Edit edit in edits) {
      now = {...now, ...edit};
      steps.add(_paths(now));
    }
    return steps;
  }

  static Map<String, String> _paths(Map<String, String?> files) => {
    for (final MapEntry(:key, :value) in files.entries)
      if (value != null)
        key.startsWith('core/')
                ? '/core/lib/${key.substring(5)}.dart'
                : '/app/lib/$key.dart':
            '$value\n',
    if (!files.containsKey('main'))
      '/app/lib/main.dart': [
        for (final MapEntry(:key, :value) in files.entries)
          if (value != null && !value.startsWith('part of'))
            "import '$key.dart' as $key;\n",
        'void main() {}\n',
      ].join(),
  };
}

/// Each is a few lines: what is in the files, and what an edit puts there.
const cases = [
  // One for every rule.
  Case(
    'the value of a constant',
    {'a': 'const k = 1;', 'b': "import 'a.dart'; const v = [k];"},
    [
      {'a': 'const k = 2;'},
    ],
    rules: {'names'},
  ),
  Case(
    'the type of a function',
    {'a': 'int f() => 1;', 'b': "import 'a.dart'; final v = f();"},
    [
      {'a': "String f() => '';"},
    ],
    rules: {'names'},
  ),
  Case(
    'a member that a class below does not name',
    {
      'a': 'abstract class A { int m(); }',
      'b':
          "import 'a.dart'; "
          'class B implements A { dynamic noSuchMethod(Invocation i) => 1; }',
    },
    [
      {'a': 'abstract class A { String m(); }'},
      {'a': 'abstract class A { String m(); int get n; }'},
    ],
    rules: {'subtypes'},
  ),
  Case(
    'a constant constructor two classes above',
    {
      'a': 'const k = 1;',
      'b': "import 'a.dart'; class A { final x = k; const A(); }",
      'c': "import 'b.dart'; class B extends A { const B(); }",
      'd': "import 'c.dart'; const v = B();",
    },
    [
      {'a': 'const k = 2;'},
    ],
    rules: {'constants'},
  ),
  Case(
    'an export of a library that gets a name',
    {
      'a': 'int f() => 1;',
      'b': "export 'a.dart';",
      'c': "import 'b.dart'; Object v = [f];",
    },
    [
      {'a': 'int f() => 1; class Duration {}'},
      {'a': 'class Duration {}', 'c': "import 'b.dart'; Object v = [1];"},
    ],
    rules: {'exports'},
  ),
  Case(
    'constants of two files that contain each other',
    {
      'a': "import 'b.dart'; const x = 1; final v = 1;",
      'b': "import 'a.dart'; const y = [x]; final w = v;",
    },
    [
      {'a': "import 'b.dart'; const x = [y]; final v = 1;"},
      {'a': "import 'b.dart'; const x = 1; final v = w;"},
      {'a': "import 'b.dart'; const x = 2; final v = 2;"},
    ],
    rules: {'circle'},
  ),
  Case(
    'a member that an edit with errors takes away, and the next brings back',
    {'a': 'int f() => 1;', 'b': "import 'a.dart'; final v = f();"},
    [
      {'a': 'int g() => missing;'},
      {'a': 'int f() => 2; int g() => 1;'},
    ],
    rules: {'references'},
  ),
  Case(
    'a name that hides one of the platform',
    {
      'a': 'int f() => 1;',
      'b': "export 'a.dart';",
      'c': "import 'b.dart'; Object v = const Duration(); Object w = f();",
    },
    [
      {'a': 'int f() => 1; class Duration { const Duration(); }'},
      {'a': 'int f() => 1;'},
    ],
    rules: {'names'},
  ),
  Case(
    'an operator',
    {
      'a': 'class A { int operator +(int o) => 1; }',
      'b': "import 'a.dart'; final v = A() + 1;",
    },
    [
      {'a': "class A { String operator +(int o) => ''; }"},
    ],
    rules: {'implicit'},
  ),
  Case(
    'a name the language calls',
    {
      'a': 'class A { int call() => 1; }',
      'b': "import 'a.dart'; final v = A()();",
    },
    [
      {'a': "class A { String call() => ''; }"},
    ],
    rules: {'implicit'},
  ),
  Case(
    'the class above a class',
    {
      'a':
          'class A { int m() => 1; } '
          "class B { String m() => ''; } class C extends A {}",
      'b': "import 'a.dart'; final v = C().m();",
    },
    [
      {
        'a':
            'class A { int m() => 1; } '
            "class B { String m() => ''; } class C extends B {}",
      },
    ],
  ),
  Case(
    'a body in a mixin',
    {
      'a': 'mixin M { int m() => 1; }',
      'b': "import 'a.dart'; class B with M {}",
    },
    [
      {'a': 'mixin M { int m() => 2; }'},
      {'a': "mixin M { String m() => ''; }"},
    ],
    rules: {'mixins'},
  ),
  // Constants.
  Case(
    'a tear-off as a constant',
    {
      'a': 'int f() => 1;',
      'b':
          "import 'a.dart'; const k = f; final v = [f]; "
          r'const r = (f, 1); String s() => "${f}";',
    },
    [
      {'a': "String f() => '';"},
      {'a': ''},
      {'a': "String f() => '';"},
    ],
  ),
  Case(
    'a tear-off of a constructor',
    {
      'a': 'class A { A(int x); A.n(); }',
      'b': "import 'a.dart'; const k = A.new; final v = (A.n, 1);",
    },
    [
      {'a': 'class A { A([String? x]); A.n(); }'},
      {'a': 'class A { A([String? x]); A.n([int? y]); }'},
    ],
  ),
  Case(
    'a tear-off that is folded away',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; const k = f is int Function();",
    },
    [
      {'a': "String f() => '';"},
      {'a': ''},
    ],
  ),
  Case(
    'a default value that is a tear-off, through a super parameter',
    {
      'a': 'int f() => 1; const k = f;',
      'b':
          "import 'a.dart'; "
          'class A { final Object? p; const A({this.p = k}); }',
      'c': "import 'b.dart'; class B extends A { const B({super.p}); }",
      'd': "import 'c.dart'; const v = B();",
    },
    [
      {'a': "String f() => ''; const k = f;"},
    ],
    rules: {'tear-offs'},
  ),
  Case(
    'a default value through a super parameter',
    {
      'a': 'class A { final int p; const A({this.p = 1}); }',
      'b': "import 'a.dart'; class B extends A { const B({super.p}); }",
      'c': "import 'b.dart'; const v = B(); final w = B();",
    },
    [
      {'a': 'class A { final int p; const A({this.p = 2}); }'},
      {'a': 'class A { final num p; const A({this.p = 2}); }'},
    ],
  ),
  Case(
    'a default value through a redirecting factory',
    {
      'a':
          'class B implements A { final int p; const B({this.p = 1}); } '
          'abstract class A { const factory A({int p}) = B; }',
      'b': "import 'a.dart'; const v = A(); final w = A();",
    },
    [
      {
        'a':
            'class B implements A { final int p; const B({this.p = 2}); } '
            'abstract class A { const factory A({int p}) = B; }',
      },
    ],
  ),
  Case(
    'a redirecting factory to a class of another library',
    {
      'a': 'class B { final int p; const B([this.p = 1]); }',
      'b':
          "import 'a.dart'; class A extends B { const A(); "
          'const factory A.n() = C; } class C extends A { const C(); }',
      'c': "import 'b.dart'; const v = A.n(); final w = A.n();",
    },
    [
      {'a': 'class B { final int p; const B([this.p = 2]); }'},
    ],
  ),
  Case(
    'an alias of a class with a constant constructor',
    {
      'a': 'class A { final x = 1; const A(); }',
      'b': "import 'a.dart'; typedef T = A;",
      'c': "import 'b.dart'; typedef U = T;",
      'd': "import 'c.dart'; const v = U(); final w = U.new;",
    },
    [
      {'a': 'class A { final x = 2; const A(); }'},
      {'a': 'class A { final x = 2; const A([int? y]); }'},
    ],
  ),
  Case(
    'an alias of a record and of a function type',
    {
      'a': 'class A {} typedef R = (A, int); typedef F = R Function(int);',
      'b': r"import 'a.dart'; R? r; F? f; final x = r?.$2;",
    },
    [
      {
        'a':
            'class A {} typedef R = (A, String); '
            'typedef F = R Function(String);',
      },
    ],
  ),
  Case(
    'an annotation',
    {
      'a': 'class A { final x = 1; const A(); } const k = A();',
      'b': "import 'a.dart'; @k void f() {} @A() class B {}",
    },
    [
      {'a': 'class A { final x = 2; const A(); } const k = A();'},
    ],
  ),
  Case(
    'a private class with a public one over it',
    {
      'a':
          'class _P { final _x = 1; const _P(); int m() => 1; } '
          'class A extends _P { const A(); }',
      'b': "import 'a.dart'; const v = A(); final w = A().m();",
    },
    [
      {
        'a':
            'class _P { final _x = 2; const _P(); int m() => 1; } '
            'class A extends _P { const A(); }',
      },
      {
        'a':
            "class _P { final _x = 2; const _P(); String m() => ''; } "
            'class A extends _P { const A(); }',
      },
    ],
  ),
  Case(
    'an enum with values and members',
    {
      'a': 'enum E { x(1), y(2); final int n; const E(this.n); }',
      'b':
          "import 'a.dart'; const v = E.x; E f([E e = .y]) => e; "
          'int g(E e) => switch (e) { .x => 1, .y => 2 };',
    },
    [
      {'a': 'enum E { x(3), y(2); final int n; const E(this.n); }'},
      {'a': 'enum E { y(3), x(2); final int n; const E(this.n); }'},
      {'a': 'enum E { y(3), x(2), z(0); final int n; const E(this.n); }'},
      {
        'b':
            "import 'a.dart'; const v = E.x; E f([E e = .y]) => e; "
            'int g(E e) => switch (e) { .x => 1, .y => 2, .z => 3 };',
      },
    ],
  ),
  // Names.
  Case(
    'names of dollars',
    {
      'a': r'int $() => 1; int $$() => 1; int a$() => 1; int $b() => 1;',
      'b':
          "import 'a.dart'; "
          r'final v = $(); final w = $$(); final x = a$(); final y = $b();',
    },
    [
      {'a': r"String $() => ''; int $$() => 1; int a$() => 1; int $b() => 1;"},
      {
        'a':
            r"String $() => ''; String $$() => ''; int a$() => 1; "
            r'int $b() => 1;',
      },
      {
        'a':
            r"String $() => ''; String $$() => ''; String a$() => ''; "
            r"String $b() => '';",
      },
    ],
  ),
  Case(
    'a name that is only in an interpolation',
    {
      'a': 'int get g => 1; const k = 1;',
      'b':
          "import 'a.dart'; "
          r"String f() => '$g'; const s = 'x$k'; String h() => 'x${g}y';",
    },
    [
      {'a': "String get g => ''; const k = 1;"},
      {'a': "String get g => ''; const k = 2;"},
    ],
  ),
  Case(
    'a name that is only in a pattern',
    {
      'a': 'class A { final int w = 1; } const k = 1;',
      'b':
          "import 'a.dart'; "
          'Object f(Object o) => switch (o) { A(:final w) => [w], k => 2, _ => 3 };',
    },
    [
      {'a': "class A { final String w = ''; } const k = 1;"},
      {'a': "class A { final String w = ''; } const k = 2;"},
    ],
  ),
  Case(
    'an extension member that is used without its extension',
    {
      'a': 'extension X on int { int m() => 1; int get g => 1; }',
      'b': "import 'a.dart'; final v = 1.m(); final w = 1.g; final t = 1.m;",
    },
    [
      {'a': "extension X on int { String m() => ''; int get g => 1; }"},
      {'a': "extension X on int { String m() => ''; String get g => ''; }"},
    ],
  ),
  Case(
    'an extension type and its members',
    {
      'a': 'extension type const Y(int i) { int m() => 1; }',
      'b': "import 'a.dart'; final v = Y(1).m(); const k = Y(1);",
    },
    [
      {'a': "extension type const Y(int i) { String m() => ''; }"},
      {'a': "extension type const Y(num i) { String m() => ''; }"},
    ],
  ),
  Case(
    'a class that only an intermediate library names',
    {
      'a': 'class A { int m() => 1; }',
      'b': "import 'a.dart'; class B { A get w => A(); }",
      'c': "import 'b.dart'; final v = B().w.m();",
      'd': "import 'c.dart'; final u = v;",
    },
    [
      {'a': "class A { String m() => ''; }"},
    ],
    rules: {'used'},
  ),
  // Inheritance.
  Case(
    'an inferred override',
    {
      'a': 'class A { int m(int x) => 1; }',
      'b': "import 'a.dart'; class B extends A { m(x) => 2; }",
      'c': "import 'b.dart'; final v = B().m;",
    },
    [
      {'a': 'class A { num m(num x) => 1; }'},
    ],
    rules: {'subtypes', 'used'},
  ),
  Case(
    'a covariant parameter',
    {
      'a': 'class A { void m(Object x) {} }',
      'b': "import 'a.dart'; class B extends A { void m(Object x) {} }",
      'c': "import 'b.dart'; class C extends B { void m(Object x) {} }",
    },
    [
      {'a': 'class A { void m(covariant Object x) {} }'},
    ],
  ),
  Case(
    'an abstract field, a late one and an external member',
    {
      'a': 'abstract class A { abstract int w; external int m(); late int l; }',
      'b':
          "import 'a.dart'; "
          'abstract class B extends A { int f() => w + m() + l; }',
    },
    [
      {
        'a':
            'abstract class A { abstract num w; external int m(); '
            'late int l; }',
        'b':
            "import 'a.dart'; "
            'abstract class B extends A { num f() => w + m() + l; }',
      },
      {
        'a':
            'abstract class A { abstract num w; external num m(); '
            'late final num l; }',
      },
    ],
  ),
  Case(
    'a named mixin application',
    {
      'a':
          'class A { final int p; const A([this.p = 1]); } '
          'mixin M { int m() => 1; }',
      'b': "import 'a.dart'; class B = A with M;",
      'c': "import 'b.dart'; const v = B(); final w = B().m();",
    },
    [
      {
        'a':
            'class A { final int p; const A([this.p = 2]); } '
            'mixin M { int m() => 1; }',
      },
      {
        'a':
            'class A { final int p; const A([this.p = 2]); } '
            "mixin M { String m() => ''; }",
      },
    ],
  ),
  Case(
    'a bound of a type parameter',
    {
      'a': 'class A {} class B extends A {} class G<T extends A> {}',
      'b': "import 'a.dart'; final v = G(); G<A>? w;",
    },
    [
      {'a': 'class A {} class B extends A {} class G<T extends B> {}'},
      {'b': "import 'a.dart'; final v = G(); G<B>? w;"},
    ],
  ),
  Case(
    'an exhaustive switch over a sealed class',
    {
      'a': 'sealed class S {} class A extends S {} class B extends S {}',
      'b':
          "import 'a.dart'; "
          'int f(S s) => switch (s) { A() => 1, B() => 2 };',
    },
    [
      {
        'a':
            'sealed class S {} class A extends S {} class B extends S {} '
            'class C extends S {}',
      },
      {
        'b':
            "import 'a.dart'; "
            'int f(S s) => switch (s) { A() => 1, B() => 2, C() => 3 };',
      },
    ],
    rules: {'header'},
  ),
  // Directives, files and the life of a session.
  Case(
    'a deferred import',
    {
      'a': 'int f() => 1;',
      'b':
          "import 'a.dart' deferred as d; "
          'Future<Object?> g() async { await d.loadLibrary(); return d.f(); }',
    },
    [
      {'a': "String f() => '';"},
    ],
  ),
  Case(
    'imports with show, hide and a prefix',
    {
      'a': 'int f() => 1; int g() => 1; int h() => 1;',
      'b':
          "import 'a.dart' show f; import 'a.dart' as p hide g; "
          'final v = f(); final w = p.h();',
    },
    [
      {'a': "String f() => ''; int g() => 1; int h() => 1;"},
      {'a': "String f() => ''; int g() => 1; String h() => '';"},
      {'a': "String f() => ''; String h() => '';"},
    ],
  ),
  Case(
    'an edit of a part',
    {
      'a': "part 'a_part.dart'; int g() => 1;",
      'a_part': "part of 'a.dart'; int f() => 1;",
      'b': "import 'a.dart'; part 'b_part.dart';",
      'b_part': "part of 'b.dart'; final v = f();",
    },
    [
      {'a_part': "part of 'a.dart'; String f() => '';"},
      {'a_part': "part of 'a.dart';", 'a': "part 'a_part.dart'; f() => 1;"},
    ],
  ),
  Case(
    'three files at once',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; final v = f();",
      'c': "import 'b.dart'; final w = v;",
    },
    [
      {
        'a': "String f() => '';",
        'b': "import 'a.dart'; final v = [f()];",
        'c': "import 'b.dart'; final w = (v, 1);",
      },
    ],
  ),
  Case(
    'a file that comes and goes',
    {'a': 'int f() => 1;', 'main': "import 'a.dart'; void main() { f(); }"},
    [
      {'b': 'int g() => 1;'},
      {'main': "import 'a.dart'; import 'b.dart'; void main() { f(); g(); }"},
      {'b': "String g() => '';"},
      {'b': null, 'main': "import 'a.dart'; void main() { f(); }"},
      {'a': "String f() => '';"},
    ],
  ),
  Case(
    'an error and its undo',
    {'a': 'int f() => 1;', 'b': "import 'a.dart'; int v = f();"},
    [
      {'a': "String f() => '';"},
      {'a': 'int f() => 1;'},
      {'a': "String f() => '';"},
      {'a': "String f() => '';", 'b': "import 'a.dart'; String v = f();"},
    ],
    rules: {'names'},
  ),
  Case(
    'errors that stay while another file is edited',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; final v = f();",
      'c': 'int g() => 1;',
    },
    [
      {'a': 'int h() => 1;'},
      {'c': "String g() => '';"},
      {'c': "import 'a.dart'; final g = h();"},
      {'a': 'int f() => 1; int h() => 1;'},
    ],
  ),
  Case(
    'errors of the edited file that stay while another is edited',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; final v = f();",
      'c': "import 'b.dart'; final w = v;",
    },
    [
      {'a': 'String f() => missing;'},
      {'c': "import 'b.dart'; final w = [v];"},
      {'a': "String f() => '';"},
    ],
  ),
  Case(
    'an error that a later round takes away',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; final v = f();",
      'c': "import 'b.dart'; int g() => v + 1;",
    },
    [
      {'a': "String f() => '';", 'c': "import 'b.dart'; int g() => v.length;"},
    ],
  ),
  Case(
    'types in a circle, with errors that stay, and their cure',
    {
      'a': "import 'b.dart'; final a = 1; int f() => 1;",
      'b': "import 'a.dart'; final b = a; int g() => 1;",
    },
    [
      {'a': "import 'b.dart'; final a = b; int f() => 1;"},
      {'a': "import 'b.dart'; final a = b; int f() => 2;"},
      {'b': "import 'a.dart'; final b = a; int g() => 2;"},
      {'b': "import 'a.dart'; final b = 2; int g() => 2;"},
      {'a': "import 'b.dart'; final a = b + 1; int f() => 2;"},
    ],
  ),
  Case(
    'types in a circle through a name that is gone',
    {
      'a':
          "import 'b.dart'; class A extends S { final int w = 1; } "
          'final x = A().w;',
      'b': "import 'a.dart'; class S { final w = x; }",
    },
    [
      {'a': "import 'b.dart'; class A extends S { } final x = A().w;"},
    ],
  ),
  Case(
    'an enum that is gone, and comes back',
    {
      'a': 'enum E { x } int f() => 1;',
      'b': "import 'a.dart'; typedef T = E; final v = [T.x];",
      'c': "import 'b.dart'; final w = T.values;",
    },
    [
      {'a': 'int f() => 2;', 'c': "import 'b.dart'; final w = [T.values];"},
      {'a': 'enum E { x, y } int f() => 1;'},
      {'a': 'enum E { x, y; int g() => 1; } int f() => 1;'},
    ],
  ),
  Case(
    'an extension type over two classes that do not agree any more',
    {
      'a': 'class A { int m([num? x]) => 1; }',
      'b': 'class B { num m([num? x]) => 1; }',
      'c':
          "import 'a.dart'; import 'b.dart'; "
          'class C implements A, B { int m([num? x]) => 1; }',
      'd':
          "import 'a.dart'; import 'b.dart'; import 'c.dart'; "
          'extension type X(C it) implements A, B {}',
    },
    [
      {'a': 'class A { int m([int? x]) => 1; }'},
      {'a': 'class A { int m([num? x]) => 1; }'},
    ],
  ),
  Case(
    'an extension type over two that both get a member',
    {
      'a': 'extension type E(int i) { int m() => 1; }',
      'b': 'extension type F(int j) {}',
      'c':
          "import 'a.dart'; import 'b.dart'; "
          'extension type X(int it) implements E, F {}',
    },
    [
      {'b': 'extension type F(int j) { int m() => 1; }'},
      {'b': 'extension type F(int j) {}'},
    ],
  ),
  Case(
    'a constant with a function, through three files',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; const Object k = f;",
      'c': "import 'b.dart'; const Object j = [k];",
      'd': "import 'c.dart'; const t = j is List<int>; const i = (j, 1);",
    },
    [
      {'a': "String f() => '';"},
      {'a': 'int f() => 1;'},
    ],
  ),
  Case(
    'a file of a package that is gone at a restart, and comes back',
    {
      'core/b': 'int f() => 1;',
      'core/c': 'int g() => 1;',
      'main':
          "import 'package:core/b.dart'; import 'package:core/c.dart'; "
          'void main() { f(); g(); }',
    },
    [
      {'core/c': 'int g() => 3;'},
      {'core/b': null},
      {'main': "import 'package:core/c.dart'; void main() { g(); }"},
      {
        'core/b': 'int f() => 1;',
        'core/c': 'int g() => 2;',
        'main':
            "import 'package:core/b.dart'; import 'package:core/c.dart'; "
            'void main() { f(); g(); }',
      },
    ],
    restart: {1, 3},
    open: 'fault 12',
  ),
  Case(
    'an edit after a restart and after one that was rejected',
    {'a': 'int f() => 1;', 'b': "import 'a.dart'; final v = f();"},
    [
      {'a': "String f() => '';"},
      {'a': 'double f() => 1;'},
      {'a': "String f() => '';"},
    ],
    restart: {0},
    reject: {1},
  ),
  Case(
    'an edit of a program from a kernel file',
    {
      'a': 'int f() => 1; const k = 1;',
      'b': "import 'a.dart'; final v = f(); const w = k;",
    },
    [
      {'a': "String f() => ''; const k = 1;"},
      {'a': "String f() => ''; const k = 2;"},
    ],
    fromKernel: true,
  ),
  Case(
    'a library with a part that is gone, after an edit that was rejected',
    {
      'a': 'int f() => 1;',
      'b': "export 'a.dart'; part 'b_part.dart';",
      'b_part': "part of 'b.dart';",
      'main': "import 'a.dart'; import 'b.dart'; void main() {}",
    },
    [
      {'b': null, 'b_part': null, 'main': "import 'a.dart'; void main() {}"},
      {'a': "String f() => '';"},
      {'a': "String f() => 'a';"},
      {'a': "String f() => 'b'; int g() => 1;"},
    ],
    reject: {1},
  ),
  Case(
    'a library that is gone, after an edit that was rejected',
    {
      'a': 'int f() => 1;',
      'b': "export 'a.dart';",
      'main': "import 'b.dart'; void main() {}",
    },
    [
      {'b': null, 'main': 'void main() {}'},
      {'a': "String f() => '';"},
      {'main': 'void main() {} int g() => 1;'},
    ],
    rules: {'unused'},
    reject: {1},
  ),
  Case(
    'an edit that a library would notice which nobody imports any more',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; final v = f();",
      'main': "import 'a.dart'; import 'b.dart'; void main() {}",
    },
    [
      {'main': "import 'a.dart'; void main() {}"},
      {'a': 'int g() => 1;'},
      {'a': "String f() => '';"},
      {'main': "import 'a.dart'; import 'b.dart'; void main() {}"},
    ],
    rules: {'unused'},
  ),
  Case(
    'a class that is gone, in a circle of imports',
    {
      'a': 'class A {} class B extends A {}',
      'b':
          "import 'c.dart'; export 'a.dart'; "
          'extension type const Y(int i) { get w => D().w; }',
      'c':
          "import 'b.dart'; class C extends B implements A {} "
          'class D extends C { final w = 7; }',
    },
    [
      {'a': 'class B extends A {}'},
      {'a': 'class A {} class B extends A {}'},
    ],
    rules: {'class'},
  ),
  Case(
    'a class that is gone, and an edit two imports away',
    {
      'a': 'class A {}',
      'b': "import 'a.dart'; typedef T = A;",
      'main': "import 'b.dart'; final v = T.new; void main() {}",
    },
    [
      {'a': '', 'main': "import 'b.dart'; final v = [T.new]; void main() {}"},
      {'a': 'class A {}'},
    ],
    rules: {'class'},
  ),
  Case(
    'a class that is gone, of a field in a pattern',
    {
      'a': 'class A { const A(); } class B extends A { const B(); }',
      'b':
          "import 'a.dart'; sealed class S {} "
          'class C extends S { final x = const B(); } '
          'class D extends S { final y = const A(); }',
      'c':
          "import 'b.dart'; export 'a.dart'; int f(S s) => "
          'switch (s) { C(:final x) => 0, D(:final y) => 1 };',
      'main': "import 'c.dart'; void main() {}",
    },
    [
      {'a': 'class B extends A { const B(); }'},
      {'a': 'class A { const A(); } class B extends A { const B(); }'},
    ],
    rules: {'class'},
  ),
  Case(
    'a class whose constant has a tear-off of its constructor',
    {
      'a':
          "import 'b.dart'; "
          "class A { const A(); final x = ''; }",
      'b':
          "import 'a.dart'; const k = A.new; "
          'class B extends A { const B(); }',
      'c': "import 'b.dart'; class C extends B { const C(); }",
      'd': "import 'c.dart'; const v = C();",
    },
    [
      {'a': "import 'b.dart'; class A { const A(); final x = [k]; }"},
    ],
  ),
  Case(
    'a class that becomes its own superclass',
    {
      'a': "import 'b.dart'; class A extends B {}",
      'b': "import 'a.dart'; class B {}",
    },
    [
      {'b': "import 'a.dart'; class B extends A {}"},
      {'b': "import 'a.dart'; class B {}"},
    ],
    rules: {'class'},
  ),
];
