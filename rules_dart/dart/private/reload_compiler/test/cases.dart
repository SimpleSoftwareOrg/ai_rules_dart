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
    this.tracksWidgets = false,
    this.evaluated = const {},
    this.isStockWrong = false,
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

  /// Whether the compilers track where widgets are made.
  final bool tracksWidgets;

  /// What a debugger evaluates after an edit, by the number of the edit: each
  /// a library, or a class as `b.B`, and an expression.
  final Map<int, List<(String, String)>> evaluated;

  /// Whether it is the stock compiler that is wrong at the last edit.
  final bool isStockWrong;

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
    'a late final variable at the top level that gets a value, and loses its setter',
    {'a': 'late final int w; ', 'b': "import 'a.dart'; void f() { w = 1; }"},
    [
      {'a': 'late final int w = 1; '},
      {'a': 'late final int w; '},
    ],
  ),
  Case(
    'a late final variable of a class that gets a value, and loses its setter',
    {
      'a': 'class A { static late final int w; }',
      'b': "import 'a.dart'; void f() { A.w = 1; }",
    },
    [
      {'a': 'class A { static late final int w = 1; }'},
      {'a': 'class A { static late final int w; }'},
    ],
  ),
  Case(
    'a late final variable of an object that gets a value, and loses its setter',
    {
      'a': 'class A { late final int w; }',
      'b': "import 'a.dart'; void f() { A().w = 1; }",
    },
    [
      {'a': 'class A { late final int w = 1; }'},
      {'a': 'class A { late final int w; }'},
    ],
  ),
  Case(
    'a record that cannot be null any more',
    {
      'a': '(int, int)? r = (1, 2);',
      'b': "import 'a.dart'; var v = r;",
      'c': "import 'b.dart'; final w = [v];",
    },
    [
      {'a': '(int, int) r = (1, 2);'},
      {'a': '(int, int)? r = (1, 2);'},
    ],
  ),
  Case(
    'a record with names that cannot be null any more, of a function and of an object',
    {
      'a': '({int x})? f() => (x: 1); class A { final ({int x})? r = (x: 1); }',
      'b': "import 'a.dart'; var v = f(); final w = A().r;",
    },
    [
      {
        'a':
            '({int x}) f() => (x: 1); class A { final ({int x})? r = (x: 1); }',
      },
      {'a': '({int x}) f() => (x: 1); class A { final ({int x}) r = (x: 1); }'},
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
  Case(
    'identical of a bool constant that a later round compiles',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; const k = false; final w = f();",
      'c': "import 'b.dart'; const z = identical(false, k); class X {}",
    },
    [
      {
        'a': "String f() => '';",
        'c':
            "import 'b.dart'; const z = identical(false, k); "
            'class X { int m() => 1; }',
      },
    ],
    open: 'fault 13, silent',
  ),
  Case(
    'an error in two files that were not edited',
    {
      'a': 'class A { const A(); }',
      'b':
          "import 'a.dart'; export 'a.dart'; "
          'class B extends A { const B(); }',
      'c':
          "import 'b.dart'; "
          'extension X on B { static const s = A(); }',
    },
    [
      {'a': 'class A { A(); }'},
    ],
  ),
  Case(
    'a constant that depends on itself, as a default value too',
    {
      'a': 'const k = const [1]; f([Object? z = k]) => z;',
      'b': "import 'a.dart'; class B { final w = k; }",
    },
    [
      {'a': 'const k = k; f([Object? z = k]) => z;'},
    ],
  ),

  // From a review: what was wrong once, and what was looked at and right.
  Case(
    'circle through a return type (c01)',
    {
      'x':
          "import 'q.dart'; class P { int get g => 1; } P h() => P(); P "
          'f() => P(); Q k() => Q();',
      'q': "import 'a.dart'; class Q { late final g = a; }",
      'a': "import 'x.dart'; final a = f().g;",
      'main':
          "import 'a.dart'; import 'q.dart'; void main() { "
          'print([a].runtimeType); }',
    },
    [
      {
        'x':
            "import 'q.dart'; class P { int get g => 1; } P h() => P(); Q "
            'f() => Q(); Q k() => Q();',
      },
    ],
    open: 'fault 20, silent',
  ),
  Case(
    'eval after narrow (e01)',
    {
      'a': 'class A { int x = 1; int old() => 1; } int top() => 1;',
      'b': "import 'a.dart'; class B extends A { int y = 2; }",
      'main':
          "import 'a.dart'; import 'b.dart'; void main() { print(A().x + "
          'B().y); }',
    },
    [
      {'a': 'class A { int x = 1; int old() => 2; } int top() => 1;'},
      {
        'a':
            'class A { int x = 1; int old() => 2; int fresh(int z) => z; } '
            'int top() => 1;',
      },
      {
        'a':
            "class A { int x = 1; String fresh(int z) => '\$z'; } int top() "
            '=> 1;',
      },
      {
        'a':
            "class A { int x = 1; num q = 2; String fresh(int z) => '\$z'; }"
            ' int top() => 1; final w = 2;',
      },
      {
        'a':
            'class A { int x = 1; num q = 2; } int top() => 1; final w = '
            "'x'; int gone = 1;",
      },
      {
        'a':
            'class A { int x = 1; num q = 2; } int top() => 1; final w = '
            "'x'; int gone = 1;",
      },
    ],
    reject: {4},
    evaluated: {
      0: [('main', 'A().x'), ('main', 'B().old()')],
      1: [
        ('main', 'A().fresh(2)'),
        ('main', 'B().fresh(1) + top()'),
        ('b.B', 'this.fresh(3)'),
        ('a.A', 'fresh(x)'),
      ],
      2: [('main', 'B().fresh(1)'), ('main', 'B().old()'), ('b.B', 'y.length')],
      3: [('main', 'w + 1'), ('main', '[w, B().y]'), ('b', 'A().q')],
      4: [('main', 'w + 1'), ('main', 'gone')],
      5: [
        ('main', 'w + 1'),
        ('main', 'w.length'),
        ('main', 'gone'),
        ('main', 'B().fresh(1)'),
      ],
    },
  ),
  Case(
    'file deleted and back (f01)',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; final v = f();",
      'main': "import 'a.dart'; import 'b.dart'; void main() { print(v); }",
    },
    [
      {'a': null},
      {'b': "import 'a.dart'; final v = [f()];"},
      {'a': "String f() => 'x';"},
      {'main': "import 'a.dart'; import 'b.dart'; void main() { print([v]); }"},
    ],
  ),
  Case(
    'deleted without users (f02)',
    {
      'a': 'int f() => 1;',
      'b': 'int g() => 1;',
      'main':
          "import 'a.dart'; import 'b.dart'; void main() { print(f() + "
          'g()); }',
    },
    [
      {'b': null, 'main': "import 'a.dart'; void main() { print(f()); }"},
      {'a': 'num f() => 2;'},
      {
        'b': 'int g() => 7; int f2() => 1;',
        'main':
            "import 'a.dart'; import 'b.dart'; void main() { print(f() + "
            'g()); }',
      },
    ],
  ),
  Case(
    'part files (f03)',
    {
      'a': "part 'p.dart'; class A { int x = 1; }",
      'p': "part of 'a.dart'; int f() => A().x; final v = f();",
      'main': "import 'a.dart'; void main() { print([v].runtimeType); }",
    },
    [
      {'p': "part of 'a.dart'; num f() => A().x; final v = f();"},
      {
        'a': "part 'p.dart'; class A { String x = 'x'; }",
        'p': "part of 'a.dart'; f() => A().x; final v = A().x;",
      },
      {'p': "part of 'a.dart'; f() => A().x; final v = (A().x, 1);"},
    ],
  ),
  Case(
    'restart after errors (f04)',
    {
      'a': 'int f() => 1;',
      'b': "import 'a.dart'; final v = f();",
      'main': "import 'b.dart'; void main() { print([v].runtimeType); }",
    },
    [
      {'a': 'String f() => nothing;'},
      {'a': "String f() => 'x';"},
      {'a': 'num f() => 1;'},
      {'a': 'double f() => x;'},
      {'a': 'double f() => 1.5;'},
    ],
    restart: {1, 3},
  ),
  Case(
    'reject then other edit (f05)',
    {
      'a': 'class A { int x = 1; } const k = 1;',
      'b': "import 'a.dart'; final v = A().x; const j = [k];",
      'main': "import 'b.dart'; void main() { print([[v].runtimeType, j]); }",
    },
    [
      {'a': 'class A { num x = 1; } const k = 2;'},
      {
        'main':
            "import 'b.dart'; void main() { print([[v].runtimeType, j, 1]);"
            ' }',
      },
      {'a': 'class A { num x = 1; } const k = 3;'},
    ],
    reject: {0},
  ),
  Case(
    'language version (g01)',
    {
      'a': 'class A {}',
      'main':
          "import 'a.dart'; class B extends A {} void main() { print(B() "
          'is A); }',
    },
    [
      {'a': '// @dart=2.19\nclass A {}'},
      {'a': 'class A {}'},
    ],
  ),
  Case(
    'header with a brace (h01)',
    {
      'a':
          'class G<T> {} class A extends G<({int x})> {} typedef F = void'
          ' Function({int p}); extension X on ({int x}) { int get q => 1;'
          ' }',
      'b':
          "import 'a.dart'; class B extends A {} final f = (x: 1).q; F? "
          'g;',
      'main':
          "import 'a.dart'; import 'b.dart'; void main() { print([B() is "
          'G<({int x})>, B() is G<({num x})>, f, [g].runtimeType]); }',
    },
    [
      {
        'a':
            'class G<T> {} class A extends G<({num x})> {} typedef F = void'
            ' Function({num p}); extension X on ({int x}) { int get q => 1;'
            ' }',
      },
      {
        'a':
            'class G<T> {} class A extends G<({num x})> {} typedef F = void'
            ' Function({num p}); extension X on ({num x}) { int get q => 1;'
            ' }',
      },
    ],
  ),
  Case(
    'sealed and enum two files (h02)',
    {
      'a':
          'sealed class S {} final class A extends S { final bool t = '
          'true; }',
      'b': "import 'a.dart'; enum E { x, y } S make() => A();",
      'main':
          "import 'a.dart'; import 'b.dart'; int f(S s, E e) => switch "
          '((s, e)) { (A(t: true), E.x) => 1, (A(t: false), E.x) => 2, '
          '(A(), E.y) => 3 }; void main() { print(f(make(), E.x)); }',
    },
    [
      {
        'a':
            'sealed class S {} final class A extends S { final bool? t = '
            'null; }',
      },
      {
        'a':
            'sealed class S {} final class A extends S { final bool t = '
            'false; }',
      },
    ],
  ),
  Case(
    'two files two rounds (r01)',
    {
      'x': 'int f() => 1; class S { const S(); final v = 1; }',
      'a':
          "import 'x.dart'; final w = f(); class A { get m => w; const "
          'A(); final s = const S(); } const ka = S();',
      'b':
          "import 'a.dart'; final z = [w]; final y = A().m; const kb = "
          '[ka, A()]; class B extends A { const B(); } int g() => 1;',
      'c':
          "import 'b.dart'; final q = (z, y); const kc = (kb, B()); var n"
          ' = g();',
      'main':
          "import 'b.dart'; import 'c.dart'; void main() { "
          'print([q.runtimeType, [n].runtimeType, kc.\$2.s.v, (kc.\$1[0] as'
          ' dynamic).v, [B().s.v].runtimeType]); }',
    },
    [
      {
        'x': "String f() => 'x'; class S { const S(); final v = 2; }",
        'b':
            "import 'a.dart'; final z = [w]; final y = A().m; const kb = "
            '[ka, A()]; class B extends A { const B(); } num g() => 1;',
      },
      {
        'x': "num f() => 1; class S { const S(); final v = 'v'; }",
        'c':
            "import 'b.dart'; final q = (y, z); const kc = (kb, B()); var n"
            ' = [g()];',
      },
      {
        'x':
            "num f() => 1; class S { const S([this.u = 1]); final v = 'v'; "
            'final int u; }',
        'main':
            "import 'b.dart'; import 'c.dart'; void main() { "
            'print([q.runtimeType, [n].runtimeType, kc.\$2.s.v, (kc.\$1[0] as'
            ' dynamic).u, [B().s.v].runtimeType]); }',
      },
      {
        'x':
            "num f() => 1; class S { const S([this.u = 3]); final v = 'w'; "
            'final int u; }',
        'b':
            "import 'a.dart'; final z = {w}; final y = [A().m]; const kb = "
            '[ka, A()]; class B extends A { const B(); } num g() => 1;',
      },
    ],
  ),
  Case(
    'two rounds and extension type const (r02)',
    {
      'a': 'extension type const E(int v) { const E.foo() : this(3); }',
      'b':
          "import 'a.dart'; class C { final E e; const C() : e = const "
          'E.foo(); const C.n([this.e = const E.foo()]); }',
      'main':
          "import 'b.dart'; const k = [C(), C.n()]; void main() { "
          'print([k[0].e, k[1].e]); }',
    },
    [
      {'a': 'extension type const E(int v) { const E.foo() : this(4); }'},
    ],
    open: 'fault 17, silent',
  ),
  Case(
    'ext type const ctor body (s01)',
    {
      'a':
          'extension type const E(int v) { const E.foo() : v = 3; const '
          'E.plus(int x) : v = x + 1; }',
      'main':
          "import 'a.dart'; const k = E.foo(); void main() { print([k, "
          'const E.plus(1)]); }',
    },
    [
      {
        'a':
            'extension type const E(int v) { const E.foo() : v = 4; const '
            'E.plus(int x) : v = x + 2; }',
      },
    ],
    open: 'fault 17, silent',
  ),
  Case(
    'two interfaces getter type (s02)',
    {
      'a': 'abstract class I { Object get x; }',
      'b': 'abstract class J { num get x; }',
      'c':
          "import 'a.dart'; import 'b.dart'; abstract class K implements "
          'I, J {}',
      'd': "import 'c.dart'; class R implements K { int get x => 1; }",
      'main':
          "import 'c.dart'; import 'd.dart'; void f(K k) { var v = [k.x];"
          ' print(v.runtimeType); } void main() { f(R()); }',
    },
    [
      {'a': 'abstract class I { int get x; }'},
    ],
  ),
  Case(
    'canonical first changes (s02b)',
    {
      'a': 'abstract class I { Object get x; }',
      'b': 'abstract class J { num get x; }',
      'c':
          "import 'a.dart'; import 'b.dart'; abstract class K implements "
          'J, I {} ',
      'd': "import 'c.dart'; class R implements K { int get x => 1; }",
      'main':
          "import 'c.dart'; import 'd.dart'; void f(K k) { var v = [k.x];"
          ' print(v.runtimeType); } void main() { f(R()); }',
    },
    [
      {'a': 'abstract class I { int get x; }'},
      {'a': 'abstract class I { num get x; }'},
      {'b': 'abstract class J { int get x; }'},
    ],
  ),
  Case(
    'superclass and interface (s02c)',
    {
      'a': 'abstract class I { num get x; num m(); }',
      'b': 'class P { int get x => 1; int m() => 1; }',
      'c':
          "import 'a.dart'; import 'b.dart'; abstract class K extends P "
          'implements I {} class Q extends K {}',
      'main':
          "import 'c.dart'; void f(K k) { var v = [k.x, k.m()]; "
          'print(v.runtimeType); } void main() { f(Q()); }',
    },
    [
      {'a': 'abstract class I { int get x; int m(); }'},
      {
        'b': 'class P { num get x => 1; num m() => 1; }',
        'a': 'abstract class I { num get x; num m(); }',
      },
    ],
  ),
  Case(
    'extension type over two classes (s02d)',
    {
      'a': 'abstract class I { Object get x; Object m(); }',
      'b': 'abstract class J { num get x; num m(); }',
      'r':
          "import 'a.dart'; import 'b.dart'; class R implements I, J { "
          'int get x => 1; int m() => 1; }',
      'c':
          "import 'a.dart'; import 'b.dart'; import 'r.dart'; extension "
          'type F(R r) implements J, I {} extension type G(R r) '
          'implements I, J {}',
      'main':
          "import 'c.dart'; import 'r.dart'; void main() { var v = "
          '[F(R()).x], w = [F(R()).m()], y = [G(R()).x], z = '
          '[G(R()).m()]; print([v.runtimeType, w.runtimeType, '
          'y.runtimeType, z.runtimeType]); }',
    },
    [
      {'a': 'abstract class I { int get x; int m(); }'},
      {'a': 'abstract class I { num get x; num m(); }'},
    ],
    open: 'fault 19, silent',
  ),
  Case(
    'extension type over extension type (s02e)',
    {
      'a': 'abstract class I { Object get x; }',
      'b': "import 'a.dart'; abstract class J { num get x; }",
      'r':
          "import 'a.dart'; import 'b.dart'; class R implements I, J { "
          'int get x => 1; }',
      'c':
          "import 'a.dart'; import 'b.dart'; import 'r.dart'; extension "
          'type F(R r) implements J, I {}',
      'd':
          "import 'c.dart'; import 'r.dart'; extension type G(R r) "
          'implements F {}',
      'main':
          "import 'd.dart'; import 'r.dart'; void main() { final v = "
          "G(R()).x; print([v].runtimeType); print(v is int ? 'int' : "
          "'no'); var l = [v]; try { l.add((2.5 as dynamic)); "
          "print('added'); } catch (_) { print('refused'); } }",
    },
    [
      {'a': 'abstract class I { int get x; }'},
    ],
    open: 'fault 19, silent',
  ),
  Case(
    'static to instance field (s03)',
    {
      'a': 'class C { static int x = 1; int get y => 2; }',
      'b': "import 'a.dart'; extension E on C { int get x => 5; }",
      'main':
          "import 'a.dart'; import 'b.dart'; void main() { print(C().x); "
          '}',
    },
    [
      {'a': 'class C { int x = 1; int get y => 2; }'},
    ],
    open: 'fault 18, silent',
  ),
  Case(
    'static to instance getter (s03b)',
    {
      'a': 'class C { static int get x => 1; }',
      'b': "import 'a.dart'; extension E on C { int get x => 5; }",
      'main':
          "import 'a.dart'; import 'b.dart'; void main() { print(C().x); "
          '}',
    },
    [
      {'a': 'class C { int get x => 1; }'},
    ],
    open: 'fault 18, silent',
  ),
  Case(
    'static to instance setter (s03c)',
    {
      'a': "class C { static set x(int v) { print('C'); } }",
      'b':
          "import 'a.dart'; extension E on C { set x(int v) { print('E');"
          ' } }',
      'main': "import 'a.dart'; import 'b.dart'; void main() { C().x = 1; }",
    },
    [
      {'a': "class C { set x(int v) { print('C'); } }"},
    ],
    open: 'fault 18, silent',
  ),
  Case(
    'instance to static getter (s03d)',
    {
      'a': 'class C { int get x => 1; }',
      'b': "import 'a.dart'; extension E on C { int get x => 5; }",
      'main':
          "import 'a.dart'; import 'b.dart'; void main() { print(C().x); "
          '}',
    },
    [
      {'a': 'class C { static int get x => 1; }'},
    ],
  ),
  Case(
    'typedef of typedef ctor (s04)',
    {
      'a': 'class C { final Object v; C([Object x = 1]) : v = [x]; }',
      'b': "import 'a.dart'; typedef T = C;",
      'c': "import 'b.dart'; typedef U = T;",
      'main':
          "import 'c.dart'; void main() { print(U(2).v); dynamic d = 1; "
          'print(U(d).v); }',
    },
    [
      {'a': 'class C { final Object v; C([num x = 1]) : v = [x]; }'},
    ],
  ),
  Case(
    'typedef of typedef const (s04b)',
    {
      'a': 'class C { final int v; const C() : v = 1; }',
      'b': "import 'a.dart'; typedef T = C;",
      'c': "import 'b.dart'; typedef U = T;",
      'main': "import 'c.dart'; const k = U(); void main() { print(k.v); }",
    },
    [
      {'a': 'class C { final int v; const C() : v = 2; }'},
    ],
  ),
  Case(
    'circle through inherited type (s05)',
    {
      'a':
          "import 'c.dart'; class D extends C { int get a => 1; } final d"
          ' = D().a;',
      'c': "import 'a.dart'; class C { final a = d; }",
      'main':
          "import 'a.dart'; import 'c.dart'; void main() { print([d, "
          'C().a]); }',
    },
    [
      {
        'a':
            "import 'c.dart'; class D extends C { get a => 1; } final d = "
            'D().a;',
      },
    ],
    open: 'fault 20, silent',
  ),
  Case(
    'circle inherited type runs (s05b)',
    {
      'a':
          "import 'c.dart'; class D extends C { int get a => 1; } final d"
          ' = D().a;',
      'c': "import 'a.dart'; class C { late final a = d; }",
      'main':
          "import 'a.dart'; import 'c.dart'; void main() { "
          'print([[d].runtimeType, [D().a].runtimeType]); }',
    },
    [
      {
        'a':
            "import 'c.dart'; class D extends C { get a => 1; } final d = "
            'D().a;',
      },
    ],
    open: 'fault 20, silent',
  ),
  Case(
    'circle through initializing formal (s05c)',
    {
      'a':
          "import 'c.dart'; class D { var a = z; D(int a); D.n(); } final"
          ' d = D.new;',
      'c': "import 'a.dart'; final z = (d, 1).\$2;",
      'e': "import 'a.dart'; final y = (d, 1).\$1;",
      'main':
          "import 'a.dart'; import 'c.dart'; import 'e.dart'; void main()"
          ' { print([d, z, y]); }',
    },
    [
      {
        'a':
            "import 'c.dart'; class D { var a = z; D(this.a); D.n(); } "
            'final d = D.new;',
      },
    ],
    open: 'fault 20, silent',
  ),
  Case(
    'ffi nested struct (s06)',
    {
      'a':
          "import 'dart:ffi'; final class A extends Struct { @Int8() "
          'external int x; @Int8() external int y; }',
      'b':
          "import 'dart:ffi'; import 'a.dart'; final class B extends "
          'Struct { external A a; @Int8() external int z; }',
      'main':
          "import 'dart:ffi'; import 'b.dart'; void main() { "
          'print(sizeOf<B>()); }',
    },
    [
      {
        'a':
            "import 'dart:ffi'; final class A extends Struct { @Int64() "
            'external int x; @Int8() external int y; }',
      },
    ],
  ),
  Case(
    'ffi through constant (s06b)',
    {
      'k': 'const int size = 4;',
      'a':
          "import 'dart:ffi'; import 'k.dart'; final class A extends "
          'Struct { @Array(size) external Array<Int8> x; }',
      'b':
          "import 'dart:ffi'; import 'a.dart'; final class B extends "
          'Struct { external A a; @Int8() external int z; }',
      'main':
          "import 'dart:ffi'; import 'b.dart'; void main() { "
          'print(sizeOf<B>()); }',
    },
    [
      {'k': 'const int size = 9;'},
    ],
  ),
  Case(
    'native address of (s07)',
    {
      'a':
          "import 'dart:ffi'; @Native<Int32 Function(Int32)>(symbol: "
          "'abs') external int abs(int x);",
      'main':
          "import 'dart:ffi'; import 'a.dart'; void main() { "
          'print(Native.addressOf<NativeFunction<Int32 '
          'Function(Int32)>>(abs) == nullptr); }',
    },
    [
      {
        'a':
            "import 'dart:ffi'; @Native<Int32 Function(Int32)>(symbol: "
            "'labs') external int abs(int x);",
      },
    ],
  ),
  Case(
    'deeply immutable (s08)',
    {
      'a':
          "@pragma('vm:deeply-immutable') final class A { final int x; "
          'A(this.x); }',
      'main':
          "import 'a.dart'; @pragma('vm:deeply-immutable') final class B "
          '{ final A a; B(this.a); } void main() { print(B(A(1)).a.x); }',
    },
    [
      {'a': 'final class A { final int x; A(this.x); }'},
    ],
    open: 'fault 22, silent',
  ),
  Case(
    'list pattern length (s09)',
    {
      'a':
          "import 'dart:collection'; class L extends ListBase<int> { int "
          'get length => 2; set length(int x) {} int operator [](int i) '
          '=> i; void operator []=(int i, int v) {} }',
      'main':
          "import 'a.dart'; void main() { var l = L(); print(switch (l) {"
          ' [var a, var b] => a + b, [var a, ...var r] => r, _ => 0 }); }',
    },
    [
      {
        'a':
            "import 'dart:collection'; class L extends ListBase<int> { int "
            'length = 2; int operator [](int i) => i; void operator []=(int'
            ' i, int v) {} }',
      },
    ],
  ),
  Case(
    'setter in subclass (s10)',
    {
      'a': "class P { set x(num v) { print('P'); } }",
      'b': "import 'a.dart'; class C extends P { final int x = 1; }",
      'main': "import 'b.dart'; void main() { C().x = 3; }",
    },
    [
      {'b': "import 'a.dart'; class C extends P { num x = 1; }"},
    ],
    open: 'fault 18, silent',
  ),
  Case(
    'setter in subclass wider (s10b)',
    {
      'a': "class P { set x(int v) { print('P'); } }",
      'b': "import 'a.dart'; class C extends P { final num x = 1; }",
      'main':
          "import 'b.dart'; void main() { dynamic d = 1.5; try { C().x = "
          "d; print('ok'); } catch (e) { print(e); } }",
    },
    [
      {'b': "import 'a.dart'; class C extends P { num x = 1; }"},
    ],
    open: 'fault 18, silent',
  ),
  Case(
    'top level setter two imports (s11)',
    {
      'a': 'final int x = 1;',
      'b': 'set x(int v) { print(v); }',
      'main': "import 'a.dart'; import 'b.dart'; void main() { x = 2; }",
    },
    [
      {'a': 'int x = 1;'},
    ],
    open: 'fault 18, silent',
  ),
  Case(
    'two libraries with one name (s12)',
    {
      'a': 'library models; class User { int get id => 1; }',
      'b':
          'library models; class User { int get id => 2; int get more => '
          '3; }',
      'c':
          "import 'a.dart' as v1; import 'b.dart' as v2; v1.User make() "
          '=> v1.User(); dynamic other() => v2.User();',
      'main':
          "import 'c.dart'; void main() { var u = make(); "
          'print([[u].runtimeType, u.id]); void Function() f = () { var l'
          ' = [make()]; try { (l as List<dynamic>).add(other()); '
          "print('same type'); } catch (_) { print('other type'); } }; "
          'f(); }',
    },
    [
      {
        'c':
            "import 'a.dart' as v1; import 'b.dart' as v2; v2.User make() "
            '=> v2.User(); dynamic other() => v2.User();',
      },
    ],
    open: 'fault 21, silent',
  ),
  Case(
    'same name constants (s12b)',
    {
      'a':
          'library models; class User { const User(); String toString() '
          "=> 'v1'; }",
      'b':
          'library models; class User { const User(); String toString() '
          "=> 'v2'; }",
      'c':
          "import 'a.dart' as v1; import 'b.dart' as v2; const Object "
          'user = v1.User(); const keep = v2.User();',
      'main':
          "import 'c.dart'; const all = [user]; void main() { print(all);"
          ' }',
    },
    [
      {
        'c':
            "import 'a.dart' as v1; import 'b.dart' as v2; const Object "
            'user = v2.User(); const keep = v2.User();',
      },
    ],
    open: 'fault 21, silent',
  ),
  Case(
    'pattern without a read (s13)',
    {
      'a': 'class C { final int x = 1; num get y => 1; } ',
      'b':
          "import 'a.dart'; class D implements C { noSuchMethod(i) => "
          '1.5; }',
      'main':
          "import 'a.dart'; void main() { print(switch (C()) { C(x: int "
          "_) => 'int', _ => 'other' }); }",
    },
    [
      {'a': 'class C { final num x = 1.5; num get y => 1; }'},
    ],
  ),
  Case(
    'pattern null check (s13b)',
    {
      'a': 'class C { final int x; C(this.x); } C make() => C(1);',
      'main':
          "import 'a.dart'; void main() { Object o = make(); if (o case "
          "C(x: Object _)) { print('value'); } else { print('null'); } "
          "print(switch (o) { C(x: int _) => 'int', _ => 'other' }); }",
    },
    [
      {'a': 'class C { final int? x; C(this.x); } C make() => C(null);'},
    ],
  ),
  Case(
    'rename named parameter (s14)',
    {
      'a':
          'class C { final int? _a; C({int? a}) : _a = a; } void f({int? '
          'p}) {}',
      'main': "import 'a.dart'; void main() { C(a: 1); f(p: 1); print(1); }",
    },
    [
      {
        'a':
            'class C { final int? _a; C({int? b}) : _a = b; } void f({int? '
            'p}) {}',
      },
      {
        'a':
            'class C { final int? _a; C({int? a}) : _a = a; } void f({int? '
            'p}) {}',
      },
      {
        'a':
            'class C { final int? _a; C({int? a}) : _a = a; } void f({int? '
            'q}) {}',
      },
    ],
  ),
  Case(
    'generic covariant override (s15)',
    {
      'a': 'class C<T> { void f(num x) {} set s(num v) {} }',
      'b':
          "import 'a.dart'; class D extends C<num> { void f(num x) {} set"
          ' s(num v) {} }',
      'main':
          "import 'b.dart'; void main() { D().f(1); D().s = 1; print(1); "
          '}',
    },
    [
      {'a': 'class C<T> { void f(T x) {} set s(T v) {} }'},
    ],
  ),
  Case(
    'mixin on (s16)',
    {
      'a': 'class A { int get x => 1; void m(int i) {} }',
      'b':
          "import 'a.dart'; mixin M on A { get x => super.x; m(i) { "
          'print([i].runtimeType); } }',
      'c': "import 'a.dart'; import 'b.dart'; class D extends A with M {}",
      'main':
          "import 'c.dart'; void main() { print([D().x].runtimeType); "
          'D().m(1); }',
    },
    [
      {'a': 'class A { num get x => 1; void m(num i) {} }'},
    ],
  ),
  Case(
    'track widgets (t01)',
    {
      'a':
          "import 'package:flutter/src/widgets/widget_inspector.dart'; "
          "import 'package:flutter/src/widgets/framework.dart'; class W "
          'extends Widget { final int n; const W(this.n); } extension X '
          'on int { W make() => W(this); }',
      'b':
          "import 'package:flutter/src/widgets/framework.dart'; import "
          "'a.dart'; class V extends W { const V(super.n); } Widget "
          'build() => const W(1); const k = V(4);',
      'main':
          "import 'package:flutter/src/widgets/widget_inspector.dart'; "
          "import 'a.dart'; import 'b.dart'; void main() { "
          'print([where(W(1)), where(V(2)), where(build()), '
          'where(3.make()), where(k)]); }',
    },
    [
      {
        'a':
            "import 'package:flutter/src/widgets/widget_inspector.dart'; "
            "import 'package:flutter/src/widgets/framework.dart'; class W "
            'extends Widget { final int n; const W(this.n, {super.key}); } '
            'extension X on int { W make() => W(this); }',
      },
      {
        'a':
            "import 'package:flutter/src/widgets/widget_inspector.dart'; "
            "import 'package:flutter/src/widgets/framework.dart'; class W "
            'extends Widget { final int n; const W(this.n, {super.key}); } '
            'extension X on int { @widgetFactory W make() => W(this); }',
      },
      {
        'a':
            "import 'package:flutter/src/widgets/widget_inspector.dart'; "
            "import 'package:flutter/src/widgets/framework.dart'; class W "
            'extends Widget { final int n; const W(this.n, {super.key}); '
            'W.other() : n = 3; } extension X on int { @widgetFactory W '
            'make() => W(this); }',
      },
      {
        'a':
            "import 'package:flutter/src/widgets/widget_inspector.dart'; "
            "import 'package:flutter/src/widgets/framework.dart'; class W "
            'extends Widget { final int n; const W(this.n, {super.key}); '
            'W.other() : n = 3; } extension X on int { W make() => W(this);'
            ' }',
      },
    ],
    tracksWidgets: true,
  ),
  Case(
    'track pragma (t02)',
    {
      'a': 'class C { C(int x); }',
      'b': "import 'a.dart'; class D extends C { D() : super(1); }",
      'main':
          "import 'a.dart'; import 'b.dart'; void main() { print([C(1), "
          'D()]); }',
    },
    [
      {'a': "@pragma('track-creation-locations') class C { C(int x); }"},
      {'a': 'class C { C(int x); }'},
    ],
    tracksWidgets: true,
  ),
  Case(
    'many dependencies (u01)',
    {
      'a':
          'class A { void _p() {} int call() => 1; int operator +(int o) '
          '=> o; void cov(covariant num n) {} T gen<T extends num>(T t) '
          '=> t; external int ext(); Iterable<int> get it => [1]; } '
          'abstract class I { int nsm(int i); } enum En { x(1), y(2); '
          'final int v; const En(this.v); } typedef R = ({int a, int b});'
          ' int? nul() => 1; Never stop() => throw 1; int fn(int i) => i;'
          ' class Cb { Cb.named({this.d = 1}); final int d; } class V<T> '
          '{ void put(T t) {} }',
      'b':
          "import 'a.dart'; class B extends A { void cov(num n) {} } "
          'class N implements I { noSuchMethod(i) => 7; } class Sup '
          'extends Cb { Sup({super.d}) : super.named(); }',
      'e1': "export 'a.dart' show En, fn, nul;",
      'e2': "export 'e1.dart' hide nul;",
      'main':
          "import 'a.dart' as p; import 'b.dart'; import 'e2.dart'; "
          "import 'e1.dart' show nul; int viaCall(p.A a) => a(); void "
          'main() { p.R r = (a: 1, b: 2); int Function() f = p.A().call; '
          'En e = .y; final t = fn; print([viaCall(B()), B() + 1, '
          '[p.A().gen(1)].runtimeType, [for (var x in B().it) '
          'x].runtimeType, (N() as dynamic).nsm(1), e.v, switch (e) { .x '
          '=> 1, .y => 2 }, r, [nul()].runtimeType, f(), t(1), '
          't.runtimeType, Sup().d]); }',
    },
    [
      {
        'a':
            'class A { void _p() {} num call() => 1; int operator +(num o) '
            '=> 2; void cov(num n) {} T gen<T extends Object>(T t) => t; '
            'external int ext(); Iterable<num> get it => [1]; } abstract '
            'class I { int nsm(int i, [int j = 1]); int more(); } enum En {'
            ' x(1), y(3); final int v; const En(this.v); } typedef R = '
            '({int a, int b}); int nul() => 1; Never stop() => throw 1; int'
            ' fn(num i) => 1; class Cb { Cb.named({this.d = 5}); final int '
            'd; } class V<T> { void put(T t) {} }',
        'main':
            "import 'a.dart' as p; import 'b.dart'; import 'e2.dart'; "
            "import 'e1.dart' show nul; num viaCall(p.A a) => a(); void "
            'main() { p.R r = (a: 1, b: 2); num Function() f = p.A().call; '
            'En e = .y; final t = fn; print([viaCall(B()), B() + 1, '
            '[p.A().gen(1)].runtimeType, [for (var x in B().it) '
            'x].runtimeType, (N() as dynamic).nsm(1), e.v, switch (e) { .x '
            '=> 1, .y => 2 }, r, [nul()].runtimeType, f(), t(1), '
            't.runtimeType, Sup().d]); }',
      },
    ],
  ),
  Case(
    'one dependency a step (u02)',
    {
      'a':
          'class A { num call() => 1; int operator +(int o) => o; T gen<T'
          ' extends num>(T t) => t; Iterable<int> get it => [1]; } '
          'abstract class I { int nsm(int i); } int? nul() => 1; int '
          'fn(int i) => i; class Cb { Cb.named({this.d = 1}); final int '
          'd; } class M0 { int get h => 1; }',
      'd': "import 'a.dart'; Object lazy() => fn;",
      'b':
          "import 'a.dart'; class N implements I { noSuchMethod(i) => 7; "
          '} class Sup extends Cb { Sup({super.d}) : super.named(); } '
          'class Sub extends Sup { Sub({super.d}); } mixin M on M0 { get '
          'h => super.h; }',
      'main':
          "import 'a.dart'; import 'b.dart'; import 'd.dart' deferred as "
          "d; import 'nope.dart' if (dart.library.io) 'a.dart' as io; "
          'class X extends M0 with M {} void main() async { await '
          'd.loadLibrary(); print([[A()()].runtimeType, [A() + '
          '1].runtimeType, [A().gen(1)].runtimeType, '
          '[...A().it].runtimeType, N().nsm(1), [nul() ?? 1].runtimeType,'
          ' [fn].runtimeType, Sub().d, [X().h].runtimeType, d.lazy(), '
          '[io.nul()].runtimeType]); }',
    },
    [
      {
        'a':
            'class A { int call() => 1; int operator +(int o) => o; T gen<T'
            ' extends num>(T t) => t; Iterable<int> get it => [1]; } '
            'abstract class I { int nsm(int i); } int? nul() => 1; int '
            'fn(int i) => i; class Cb { Cb.named({this.d = 1}); final int '
            'd; } class M0 { int get h => 1; }',
      },
      {
        'a':
            'class A { int call() => 1; num operator +(int o) => o; T gen<T'
            ' extends num>(T t) => t; Iterable<int> get it => [1]; } '
            'abstract class I { int nsm(int i); } int? nul() => 1; int '
            'fn(int i) => i; class Cb { Cb.named({this.d = 1}); final int '
            'd; } class M0 { int get h => 1; }',
      },
      {
        'a':
            'class A { int call() => 1; num operator +(int o) => o; num '
            'gen<T extends num>(T t) => t; Iterable<num> get it => [1]; } '
            'abstract class I { int nsm(int i, {int q = 2}); } int? nul() '
            '=> 1; int fn(int i) => i; class Cb { Cb.named({this.d = 1}); '
            'final int d; } class M0 { int get h => 1; }',
      },
      {
        'a':
            'class A { int call() => 1; num operator +(int o) => o; num '
            'gen<T extends num>(T t) => t; Iterable<num> get it => [1]; } '
            'abstract class I { int nsm(int i, {int q = 2}); } num? nul() '
            '=> 1; num fn(int i) => i; class Cb { Cb.named({this.d = 4}); '
            'final int d; } class M0 { num get h => 1; }',
      },
      {
        'a':
            '/// Only a comment.\nclass A { int call() => 1; num operator '
            '+(int o) => o; num gen<T extends num>(T t) => t; Iterable<num>'
            ' get it => [1]; } abstract class I { int nsm(int i, {int q = '
            '2}); } num? nul() => 1; num fn(int i) => i; class Cb { '
            'Cb.named({this.d = 4}); final int d; } class M0 { num get h =>'
            ' 1; }',
      },
    ],
  ),
  Case(
    'shadowing by a new name (u03)',
    {
      'a': 'int one() => 1;',
      'b': "export 'a.dart'; int two() => 2;",
      'c': "String late1() => 'c';",
      'main':
          "import 'b.dart'; import 'c.dart'; class P { String three() => "
          "'inherited'; } class Q extends P { f() => three(); } void "
          'main() { print([one(), two(), late1(), Q().f(), max(1, 2)]); }'
          ' int max(int a, int b) => a;',
    },
    [
      {'a': "int one() => 1; String three() => 'top'; int min() => 1;"},
      {
        'a':
            "int one() => 1; String three() => 'top'; String late1() => "
            "'a';",
      },
      {'a': 'int one() => 1; int max(int a, int b) => b;'},
    ],
  ),
  Case(
    'abstract field and covariance (u04)',
    {
      'a':
          'abstract class A<T> { abstract T v; void add(num n); } mixin '
          'M<T> { T? held; void keep(T t) { held = t; } }',
      'b':
          "import 'a.dart'; class B extends A<int> with M<num> { int v = "
          '1; void add(covariant num n) {} }',
      'main':
          "import 'b.dart'; import 'a.dart'; void main() { A<Object> a = "
          'B(); M<Object> m = B(); String t(void Function() f) { try { '
          "f(); return 'ok'; } catch (_) { return 'error'; } } "
          "print([t(() { a.v = 'x'; }), t(() { m.keep('x'); }), t(() { "
          'a.add(1); })]); }',
    },
    [
      {
        'a':
            'abstract class A<T> { abstract T v; void add(num n); } mixin '
            'M<T> { Object? held; void keep(Object? t) { held = t; } }',
      },
      {
        'a':
            'abstract class A<T> { T get v; set v(covariant Object? x); '
            'void add(num n); } mixin M<T> { Object? held; void '
            'keep(covariant Object? t) { held = t; } }',
      },
    ],
  ),
  Case(
    'does a restart cure it (z01)',
    {
      'a':
          'extension type const E(int v) { const E.foo() : v = 3; } int '
          'q() => 1;',
      'main': "import 'a.dart'; const k = E.foo(); void main() { print(k); }",
    },
    [
      {
        'a':
            'extension type const E(int v) { const E.foo() : v = 4; } int '
            'q() => 1;',
      },
      {},
      {
        'a':
            'extension type const E(int v) { const E.foo() : v = 4; } int '
            'q() => 2;',
      },
    ],
    restart: {1},
    open: 'fault 17, silent',
  ),
  Case(
    'error missed after restart (z02)',
    {
      'a':
          "@pragma('vm:deeply-immutable') final class A { final int x; "
          'A(this.x); }',
      'main':
          "import 'a.dart'; @pragma('vm:deeply-immutable') final class B "
          '{ final A a; B(this.a); } void main() { print(B(A(1)).a.x); }',
    },
    [
      {'a': 'final class A { final int x; A(this.x); }'},
      {'a': 'final class A { final int x; A(this.x); } int q() => 1;'},
    ],
    restart: {1},
    open: 'fault 22, silent',
  ),

  // Found by random programs of few names.
  Case(
    'a new class with a field named like a variable',
    {
      'a': 'late final num x = 6;',
      'main': "import 'a.dart'; void main() { print(x); }",
    },
    [
      {'a': 'late final num x = 6; class P { final int x; P(this.x); }'},
    ],
    open: 'fault 23, told',
  ),
  Case(
    'a new class with a method named like a function',
    {
      'a': 'int m() => 8;',
      'main': "import 'a.dart'; void main() { print(m()); }",
    },
    [
      {'a': 'int m() => 8; class S { int m() => 1; }'},
    ],
    open: 'fault 23, told',
  ),
  Case(
    'a new class with a setter named like a setter',
    {'a': 'set x(int v) {}', 'main': "import 'a.dart'; void main() { x = 1; }"},
    [
      {'a': 'set x(int v) {} class D { late int x; }'},
    ],
    open: 'fault 23, told',
  ),
  Case(
    'a new class with a getter named like a function',
    {
      'a': 'Object x() => 4;',
      'main': "import 'a.dart'; void main() { print(x()); }",
    },
    [
      {'a': 'Object x() => 4; class S { int get x => 1; }'},
    ],
    open: 'fault 23, told',
  ),
  Case(
    'an export of a setter, in a circle',
    {
      'a': "import 'c.dart'; int get m => 1; set m(Object v) {}",
      'c': "import 'b.dart' as p;",
      'b': "export 'a.dart'; final m = 1; late final Object z;",
      'main': "import 'b.dart' as p; void main() {}",
    },
    [
      {'b': "export 'a.dart'; final m = 1; late final int z;"},
    ],
    open: 'fault 24, silent',
  ),
  Case(
    'a name from two imports, a function and a getter',
    {
      'a': 'int z() => 1;',
      'b': 'get z => 6; set z(v) {} class B {}',
      'main': "import 'a.dart'; import 'b.dart'; final v = [z()]; class S { int get y => 1; } void main() {}",
    },
    [
      {'b': 'get z => 6; set z(v) {} class B { int get y => 2; }'},
    ],
    isStockWrong: true,
  ),
  Case(
    'a name from two imports, and an edit of the user',
    {
      'a': 'int z() => 1;',
      'b': 'get z => 6; set z(v) {} class B {}',
      'main': "import 'a.dart'; import 'b.dart'; final v = [z()]; class S { int get y => 1; } void main() {}",
    },
    [
      {
        'main': "import 'a.dart'; import 'b.dart'; final v = [z(), 1]; class S { int get y => 1; } void main() {}",
      },
    ],
  ),
  Case(
    'a setter of a name from two imports',
    {
      'a': 'Object z([Object p = 1]) => 1;',
      'b': 'int get z => 5; set z(int v) {} class C {}',
      'main': "import 'a.dart'; import 'b.dart'; void v() { z = 2; } class S { int get x => 1; } void main() {}",
    },
    [
      {'b': 'int get z => 5; set z(int v) {} class C { Object get x => 3; }'},
    ],
    isStockWrong: true,
  ),
  Case(
    'a setter of a name from two imports, and an edit of the user',
    {
      'a': 'Object z([Object p = 1]) => 1;',
      'b': 'int get z => 5; set z(int v) {} class C {}',
      'main': "import 'a.dart'; import 'b.dart'; void v() { z = 2; } class S { int get x => 1; } void main() {}",
    },
    [
      {
        'main': "import 'a.dart'; import 'b.dart'; void v() { z = 3; } class S { int get x => 1; } void main() {}",
      },
    ],
  ),
  Case(
    'constants of a widget with the pragma of tracking',
    {
      'core/l3':
          'library models;\nimport '
          "'package:flutter/src/widgets/framework.dart';\nimport "
          "'package:flutter/src/widgets/widget_inspector.dart';\n@pragma('track-creation-locations')\nclass"
          ' A extends Widget {\n  int x([int p = 1]) => 3;\n  const A();\n}',
      'l4':
          "import 'package:flutter/src/widgets/framework.dart';\nimport "
          "'package:flutter/src/widgets/widget_inspector.dart';\nimport "
          "'package:core/l3.dart';\nconst k = A();",
      'l6':
          'library models;\nimport '
          "'package:flutter/src/widgets/framework.dart';\nimport "
          "'package:flutter/src/widgets/widget_inspector.dart';\nimport "
          "'package:app/l4.dart' as p_l4;",
      'main':
          "import 'package:flutter/src/widgets/framework.dart';\nimport "
          "'package:flutter/src/widgets/widget_inspector.dart';\nimport "
          "'package:app/l6.dart' as p_l6;\nvoid main() {}",
    },
    [
      {
        'core/l3':
            'library models;\nimport '
            "'package:flutter/src/widgets/framework.dart';\nimport "
            "'package:flutter/src/widgets/widget_inspector.dart';\n@pragma('track-creation-locations')\nclass"
            ' A extends Widget {\n  int x([int p = 7]) => 3;\n  const A();\n}',
      },
    ],
    tracksWidgets: true,
    open: 'fault 29, told by the test',
  ),
  Case(
    'a getter over an export with a setter of its name',
    {
      'core/l1':
          'library models;\nclass D {\n  set y(Object v) {}\n  D.n({int y = '
          '1});\n}',
      'core/l2':
          "library models;\nimport 'package:core/l3.dart';\nclass B {\n  "
          'Object y([Object p = 1]) => 0;\n}\nvar r = [(x, 1)];',
      'core/l3':
          "library models;\nexport 'package:app/l4.dart';\nint get x => 2;",
      'l4':
          "import 'package:app/l5.dart' as p_l5;\nget x => (p_l5.D.n, 1); "
          'set x(v) {}',
      'l5': "library models;\nexport 'package:core/l1.dart';",
      'main': "import 'package:core/l2.dart' as p_l2;\nvoid main() {}",
    },
    [
      {
        'core/l1':
            'library models;\nclass D {\n  int get y => 4; set y(int v) {}\n  '
            'D.n({int y = 1});\n}',
      },
    ],
    open: 'fault 31, silent',
  ),
  Case(
    'a getter over an export with a setter of its name, and an edit of the user',
    {
      'l2': "import 'l3.dart'; var r = [(x, 1)];",
      'l3': "export 'l4.dart'; int get x => 2;",
      'l4': 'get x => (1, 1); set x(v) {}',
      'main': "import 'l2.dart'; void main() {}",
    },
    [
      {'l2': "import 'l3.dart'; var r = [(x, 2)];"},
    ],
  ),
  Case(
    'a restart after an edit that was rejected',
    {
      'f': 'class F {}',
      'e': "import 'f.dart'; extension type const E(int it) {} int s = 0;",
      'main': "import 'e.dart'; void main() {}",
    },
    [
      {'f': 'class F { set s(int v) {} }'},
      {'f': 'class F {}'},
    ],
    reject: {0},
    restart: {1},
    open: 'fault 28, a crash at a restart',
  ),
  Case(
    'a restart after an edit that was rejected and another one',
    {
      'f': 'class F {}',
      'e': "import 'f.dart'; extension type const E(int it) {} int s = 0;",
      'main': "import 'e.dart'; void main() {}",
    },
    [
      {'f': 'class F { set s(int v) {} }'},
      {'f': 'class F {}', 'main': "import 'e.dart'; void main() { 1; }"},
    ],
    reject: {0},
    open: 'fault 28, a crash at a restart',
  ),
  Case(
    'two members of one name',
    {
      'a': 'class A { void m() {} }',
      'main': "import 'a.dart'; void main() => A().m();",
    },
    [
      {'a': 'class A { void m() {} void m() {} }'},
      {'a': 'class A { void m() {} void n() {} }'},
    ],
    open: 'fault 30, told',
  ),
  Case(
    'two functions of one name',
    {'a': 'void m() {}', 'main': "import 'a.dart'; void main() => m();"},
    [
      {'a': 'void m() {} void m() {}'},
      {'a': 'void m() {} void n() {}'},
    ],
    open: 'fault 30, told',
  ),
];
