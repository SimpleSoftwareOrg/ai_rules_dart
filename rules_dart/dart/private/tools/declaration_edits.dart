/// Forms of declarations and an edit of each, for the tests of every comparison
/// that decides that work can be left out: when a fresh run changes with an
/// edit, what is compared must have changed too. Nothing here knows what is
/// compared.
library;

/// A library before and after an edit of one [kind], in one [form].
final class DeclarationEdit {
  const DeclarationEdit(
    this.form,
    this.kind,
    this.before,
    this.after, {
    this.part,
    this.reader,
  });

  final String form;
  final String kind;
  final String before;
  final String after;

  /// The library's part, before and after. `NAME` in a text is the library's
  /// file name without its extension.
  final (String, String)? part;

  /// The one library that reads this one, or null.
  final String? reader;

  /// The files of the library as [name], by file name.
  Map<String, String> files(String name, {required bool edited}) => {
    '$name.dart': (edited ? after : before).replaceAll('NAME', name),
    if (part case (final String before, final String after))
      '${name}_part.dart': (edited ? after : before).replaceAll('NAME', name),
  };

  /// Libraries that read this one, which is at [uri]: [reader], or for a form
  /// with an edit of each kind, those of [_readers] that can.
  Map<String, String> readers(String uri) {
    if (kind == 'part' && reader == null) return const {};
    final Set<String> names = {
      for (final Match m in RegExp(r'\w+').allMatches(before)) m[0]!,
    };
    return {
      if (reader case final String text)
        'its own': "import '$uri';\n$text"
      else
        for (final MapEntry(key: (what, needs), :value) in _readers.entries)
          if (names.containsAll(needs.split(' ')))
            what: "import 'help.dart';\nimport '$uri';\n$value\n",
    };
  }
}

/// What every library of a [DeclarationEdit] may import, as `help.dart`.
const declarationHelp = '''
class I {}
class I2 extends I {}
class K {}
class A { const A(Object? o); }
''';

/// Every form with every kind of edit that changes it.
List<DeclarationEdit> declarationEdits() => [
  for (final MapEntry(key: form, value: text) in _forms.entries)
    for (final MapEntry(key: kind, value: edit) in _edits.entries)
      if (edit(text) case (final String before, final String after)
          when before != after)
        DeclarationEdit(form, kind, before, after),
  _belowMoreLines,
];

/// The forms of which the analyzer's API signature leaves out an initializer
/// that a constant elsewhere is made of (#1719).
const formsWithMissedValue = {
  'class const P(), no constructor, field',
  'class const P(), no constructor, two fields',
  'class const P(), body, field',
  'class const P(), assert, field',
  'class const P.n(), no constructor, field',
  'class const P([int a = 0]), no constructor, field',
  'class const P([final int a = 0]), no constructor, field',
  'mixin class const P(), no constructor, field',
  'final class const P(), no constructor, field',
  'class const P<T>(), no constructor, field',
  'class /* c */ const P(), no constructor, field',
  'second field',
  'field of a second class',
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

/// The forms that do not compile: a constant that fails elsewhere is what they
/// are for.
const Set<String> formsThatFail = {
  ...formsWithMissedMove,
  'failing superclass',
};

/// `@` is a constant expression, `#` the metadata that holds one.
final Map<String, String> _forms = {
  ..._whole,
  for (final MapEntry(key: head, value: names) in _heads.entries)
    for (final name in names)
      for (final MapEntry(key: kind, value: member) in _members.entries)
        if (!_isConst(head, name) || !_neverConst.contains(kind))
          '$head, $name, $kind': '$head { ${_constructors[name]} $member }',
};

const _ofConst = ['no constructor', 'factory', 'body', 'assert'];

/// The heads of a class, with the constructors that each can have.
const Map<String, List<String>> _heads = {
  'class P': ['no constructor', 'constructor', 'new'],
  'class P()': ['no constructor', 'body', 'assert'],
  'class const P()': _ofConst,
  'class const P.n()': ['no constructor', 'body', 'assert'],
  'class const P([int a = 0])': _ofConst,
  'class const P([final int a = 0])': _ofConst,
  'mixin class const P()': ['no constructor', 'factory', 'body'],
  'final class const P()': _ofConst,
  'class const P<T>()': _ofConst,
  'class /* c */ const P()': _ofConst,
};

const _constructors = {
  'no constructor': '',
  'constructor': 'const P();',
  'new': 'const new();',
  'factory': 'const factory P.f() = P;',
  'body': 'this;',
  'assert': 'this : assert(true);',
};

bool _isConst(String head, String constructor) =>
    head.contains('const') || _constructors[constructor]!.contains('const');

/// The [_members] that no class with a const constructor can have.
const _neverConst = {'variable', 'late field'};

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
  'second field': 'class const P() { final Object n = 1; final Object o = @; }',
  'field of a second class':
      'class const Q() { final Object n = 1; } '
      'class const P() { final Object o = @; }',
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
      'class P { final Object o; const P.n(this.o); '
      'const new() : this.n(@); }',
  'named new': 'class P { final Object o = @; const new n(); }',
  'enum default': 'enum const P([Object a = @]) { a, b }',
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
      'mixin M { final Object o = @; } class P with M { P(); }',
  'mixin field below a primary constructor':
      'mixin M { final Object o = @; } class P() with M;',
  'mixin constant': 'mixin M { static const Object o = @; }',
  'extension constant': 'extension M on int { static const Object o = @; }',
  'constant': 'const Object o = @;',
  'untyped constant': 'const o = @;',
  'final variable': 'final Object o = @;',
  'untyped final variable': 'final o = @;',
  'function': 'void o([Object a = @]) {}',
  'annotated function': '# void o() {}',
  'annotated typedef': '# typedef T = int;',
  'superclass': 'class S { final Object o = @; } class P() extends S;',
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

/// The place told for the finding of the reader leaves the ignored line.
const _belowMoreLines = DeclarationEdit(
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
);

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
