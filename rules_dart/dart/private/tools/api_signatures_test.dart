import 'dart:math';
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import 'api_signatures.dart';
import 'placed_initializers.dart';
import 'primary_const.dart';

void main() {
  final signature = Uint8List(16);
  List<int>? complete(String content) =>
      completeApiSignature(signature, content);

  /// What [placedInitializers] finds in [content].
  List<String> placed(String content) => [
    for (final (:int start, :int end) in placedInitializers(content))
      content.substring(start, end),
  ];

  test('covers the initializers the analyzer leaves out', () {
    for (final before in [
      'class const C() { final int a = 1; }',
      'class const C.named(int b) { final int a = 1, c = b; }',
      'class\n  const C() { late final int a = 1; }',
      'class // const\n const C() { final int a = 1; }',
      'mixin class const C() { final int a = 1; }',
      // The analyzer reports this one, and reads it all the same.
      '// @dart=3.0\nclass const C() { final int a = 1; }',
      'class A {} class B {} class const C() { final int a = 1; }',
    ]) {
      expect(complete(before), isNotNull, reason: before);
      expect(complete(before), complete(before), reason: before);
      final String after = before.replaceFirst('a = 1', 'a = 2');
      expect(complete(after), isNot(complete(before)), reason: before);
    }
  });

  test('finds the word class followed by the word const', () {
    for (final String content in [
      'class const C();',
      'class\r\n\tconst C();',
      'class/**/const C();',
      'class//\nconst C();',
      'final class const C();',
      ';class const',
      'class // of\n  // const\n  const C();',
      'classclass class const',
      for (var i = 0; i < 6; i++) '${'s' * i} class const C();',
    ]) {
      expect(mayDeclarePrimaryConst(content), isTrue, reason: content);
    }
    for (final String content in [
      'the superclass constructor',
      'superclass const C();',
      'the class constructor',
      'the class/member',
      '/// The class\n/// const constructors have.',
      for (var i = 0; i <= 5; i++) 'class'.substring(0, i),
      'class C { const C(); }',
    ]) {
      expect(mayDeclarePrimaryConst(content), isFalse, reason: content);
    }
  });

  test('covers where an initializer of a constant stands', () {
    for (final before in [
      'class C { const C(); final int a = 1; int m() => 1; }',
      'class const C() { final int a = 1; int m() => 1; }',
    ]) {
      final List<int>? was = complete(before);
      expect(was, isNotNull, reason: before);
      // An edit below moves nothing, one above or within does.
      expect(complete(before.replaceFirst('=> 1', '=> 12')), was);
      expect(complete('$before\n\nint x = 1;'), was);
      for (final String after in [
        '\n$before',
        ' $before',
        before.replaceFirst('final', ' final'),
        before.replaceFirst('= 1', '=  1'),
        before.replaceFirst('= 1', '= /**/ 1'),
      ]) {
        expect(complete(after), isNot(was), reason: after);
      }
    }
  });

  test('finds the fields a constant is made with', () {
    for (final (String content, List<String> found) in [
      (
        'class C { const C(); final a = 1, b = f<int, int>(); }',
        ['= 1, b = f<int, int>()'],
      ),
      ('class C { const C.n(); @a late final int a = 1; }', ['= 1']),
      ('class C { final int a = 1; const factory C() = D; }', ['= 1']),
      ('class C { const C(); const int a = 1; }', ['= 1']),
      for (final constructor in [
        'class const C();',
        'class /**/ const C<T>();',
        'class C { const C(); }',
        'class C { const C.n(); }',
        'class C { @a const C(); }',
        'class C { @a() const C(); }',
        'class C { int a; const C(); }',
        'class C { /* , */ const C(); }',
        'class C { // a,\n const C(); }',
        'class C { // return\n const C(); }',
        'class C { external const C(); }',
        'class C { const new(); }',
        'class C { const factory C() = D; }',
        'class C { const factory() = D; }',
        'class C { const /**/ C(); }',
        'class C { const C /**/ (); }',
        'class C { const new n(); }',
        'class C { @when const C(); }',
        'class C { @a.await const C(); }',
        'class C { @static const C(); }',
      ])
        (
          constructor.endsWith(';') && !constructor.contains('{')
              ? constructor.replaceFirst(';', ' { final int a = 1; }')
              : constructor.replaceFirst(RegExp(r'}$'), ' final int a = 1; }'),
          ['= 1'],
        ),
      ('mixin class const C.n() { final int a = 1; }', ['= 1']),
      (
        'class C { const C(); final int factory = 1, static = 2; }',
        ['= 1, static = 2'],
      ),
      ('class C { const C(); final int factory, a = 1; }', ['= 1']),
      ('class C { const C() : this.n(1); C.n(a); }', ['this.n(1)']),
      ('class C { const C() : this /**/ (a, b: 1); }', ['this /**/ (a, b: 1)']),
      ('class C { const C() : assert(a), this._(); }', ['this._()']),
      ('extension type const C(int i) { const C.n() : this(1); }', ['this(1)']),
      ('class C { const C() : this.a = 1, super(); C.b() : this(); }', []),
      // What comes before in the class or the file ends where it ends.
      for (final member in [
        'C.b() : x = 1 { f(); }',
        'C.b() : x = {1: 2}, y = z ? {} : a { f(); }',
        'C.b() : x = {1}, y = const D();',
        'C.b() : x = {1} as T, y = () => 1 { f(); }',
        'C.b() : x = {1}.y { f(); }',
        'as() {}',
        '@b(1) f() {}',
        '(int, int) f() {}',
        'int get x => 1;',
        'operator ==(o) => a == o;',
        'operator []=(int a, b) {}',
        'operator >=(o) { return a >= o; }',
        'int get operator => 1;',
        'static final x = {1}, y = 2;',
        'static const x = [1];',
        'factory C.f() = D;',
        'var x = () { final y = 1; };',
        'm({int a = 1, final b = 2}) { final c = 3; const d = 4; }',
        r'''m() { '${"}"}'; r'\'; "'"; '\'}'; }''',
        "m() { r'''}'''; '''}'''; }",
        '/* } /* */ } */ // }',
        '({int a}) r() => (a: 1);',
        'void Function({int a}) get g => ({int a = 1}) {};',
      ]) ...[
        ('class C { const C(); $member\n final int a = 1; }', ['= 1']),
        (
          'class A { $member\n } class C { const C(); final int a = 1; }',
          ['= 1'],
        ),
      ],
      ('#!/bin/{\nclass C { const C(); final int a = 1; }', ['= 1']),
      ('class C { @ // c\nwhen const C(); final int a = 1; }', ['= 1']),
      ('class C { @a. // c\nyield const C(); final int a = 1; }', ['= 1']),
      ('class C { final x = 1 ~//* c */ 2; const C(); }', ['= 1 ~//* c */ 2']),
      ('final x = (1 ~//* { */ 2); class C { const C(); int a = 1; }', []),
      // Nothing is read after the last const constructor's class.
      ('class C { const C(); final int a = 1; } )', ['= 1']),
      // The whole file where the brackets do not match.
      for (final broken in [
        'class C { const C(); final int a = 1;',
        "var a = '; class C { const C(); }",
        "var a = '\n'; class C { const C(); }",
        '/* /* */ class C { const C(); }',
        ') class C { const C(); }',
        'class C { const C(); m() { ( } }',
        r"var a = '${; class C { const C(); }",
        r"var a = '\'; class C { const C(); }",
      ])
        (broken, [broken]),
    ]) {
      expect(placed(content), found, reason: content);
    }
  });

  test('covers nothing a body edit changes', () {
    const before = 'class const C() { final int a = 1; int m() => 1; }';
    expect(complete(before.replaceFirst('=> 1', '=> 2')), complete(before));
  });

  test('leaves the signature of any other file alone', () {
    for (final content in [
      '',
      'class',
      'class const',
      'class C { final int a = 1; }',
      'class C { const C(this.a); final int a; int b = 1; }',
      'class C { static const c = C(); final int a = 1; }',
      'class C { const C() : a = 1; final int a; }',
      'class C { const C(); int m() { final a = 1; return a; } }',
      'final a = <int>{1}, b = const C();',
      'void f() { final a = 1; const b = 2; }',
      'class A = B with C; final a = {const D()};',
      // Only the enum itself makes its constants.
      'enum E { a; const E(); final int b = 1; }',
      'mixin M { final int a = 1; }',
      'extension type const T(int a) { static const b = 1; }',
      'class C { final int a = 1; D get b => const D(); }',
      'class C { final int a = 1; D b = const D(); }',
      'class C { final int a = 1; C() : b = {1}, c = const D(); }',
      'class C() { final int a = 1; }',
      'class const C(final int a);',
      'class const C() { static final int a = 1; }',
      'class const C() { final int a; this : a = 1; }',
      '// a class const\nint a = 1;',
    ]) {
      expect(complete(content), isNull, reason: content);
    }
  });

  test('finds what the syntax tree has in random classes', () {
    final random = Random(1);
    var compared = 0;
    var found = 0;
    while (compared < 2000) {
      final String content = _RandomClass(random).write();
      final ParseStringResult parsed = parseString(
        content: content,
        featureSet: FeatureSet.latestLanguageVersion(),
        throwIfDiagnostics: false,
      );
      if (parsed.errors.isNotEmpty) continue;
      compared++;
      final List<AstNode> expected = _placedNodes(parsed.unit);
      found += expected.length;
      final List<({int start, int end})> places = placedInitializers(content);
      bool isIn(({int start, int end}) place, AstNode node) =>
          place.start <= node.offset && place.end >= node.end;
      for (final node in expected) {
        expect(
          places.any((place) => isIn(place, node)),
          isTrue,
          reason: '$node in:\n$content',
        );
      }
      for (final place in places) {
        expect(
          expected.any((node) => isIn(place, node)),
          isTrue,
          reason: '$place is not needed in:\n$content',
        );
      }
    }
    expect(found, greaterThan(500));
  });
}

/// What of [unit]'s classes a constant of another file shows the place of.
List<AstNode> _placedNodes(CompilationUnit unit) => [
  for (final ClassDeclaration declaration
      in unit.declarations.whereType<ClassDeclaration>())
    if (declaration.body.members.any(_isConstConstructor))
      for (final ClassMember member in declaration.body.members)
        if (member is FieldDeclaration &&
            !member.isStatic &&
            member.fields.isFinal)
          for (final VariableDeclaration field in member.fields.variables)
            ?field.initializer
        else if (member is ConstructorDeclaration &&
            _isConstConstructor(member))
          ...member.initializers.whereType<RedirectingConstructorInvocation>(),
];

bool _isConstConstructor(ClassMember member) =>
    member is ConstructorDeclaration && member.constKeyword != null;

/// Writes a class `C` out of what is easily read wrong: words that are no
/// reserved ones as names, brackets in strings and comments, and expressions
/// that look like members.
final class _RandomClass {
  _RandomClass(this._random);

  final Random _random;

  static const _names = [
    ...['a', r'$c', 'constant', 'finalB', 'when', 'await', 'yield', 'factory'],
    ...['static', 'operator', 'late', 'external', 'covariant', 'mixin', 'get'],
    ...['set', 'of', 'show', 'on', 'base', 'required', 'abstract', 'type'],
  ];

  String write() {
    final List<String> members = [
      for (var i = _random.nextInt(4); i > 0; i--) _member(),
      if (_random.nextInt(5) > 0) _constConstructor(),
    ]..shuffle(_random);
    return '${_annotation()}class C${_maybe()}{${_gap()}'
        '${members.join(_gap())}}\n';
  }

  T _any<T>(List<T> values) => values[_random.nextInt(values.length)];

  String _name() => _any(_names);

  String _gap() =>
      _any([' ', ' ', '\n', ' /* , = ( { */ ', ' // return = {\n']);

  String _maybe() => _any(['', '', _gap()]);

  String _annotation() => _any([
    '',
    '@${_any(['', 'a.'])}${_name()}${_any(['', '(1)', '({1: "}"})'])}${_gap()}',
  ]);

  String _expression([int depth = 0]) {
    if (depth > 2) return '1';
    String inner() => _expression(depth + 1);
    return switch (_random.nextInt(12)) {
      0 => "'}'",
      1 => r"'${{1: '}'}}'",
      2 => r"r'\'",
      3 => 'const <int>[]',
      4 => 'a ? {1} : const D()',
      5 => '(${inner()}, b: ${inner()})',
      6 => '[${inner()}, ${inner()}]',
      7 => '() { final x = ${inner()}; return x; }',
      8 => '() => ${inner()}',
      9 => '{${inner()}} as Object',
      10 => 'switch (1) { _ when true => ${inner()} }',
      _ => '1',
    };
  }

  String _member() {
    final String name = _name();
    final String value = _expression();
    final String type = _any(['', 'Object?', 'Map<a, b<c>>', '(int, {int s})']);
    final equals = '${_maybe()}=${_maybe()}';
    return _annotation() +
        switch (_random.nextInt(10)) {
          0 || 1 => 'final${_gap()}$type${_gap()}$name$equals$value;',
          2 => 'final Object? $name,${_gap()}${_name()}2$equals$value;',
          3 => 'static final $name$equals$value;',
          4 => 'late final $name$equals$value;',
          5 => 'var $name$equals$value;',
          6 => 'get $name => $value;',
          7 => 'f() { return $value; }',
          8 => 'C.$name() : a = $value { var x = 1; }',
          _ => 'operator []=(int a, int b) {}',
        };
  }

  String _constConstructor() {
    final String name = _any(['C', 'C.n', 'new', 'new n', 'factory C.f']);
    final String rest = _any([
      '',
      ' : a = ${_expression()}',
      ' : this.a = ${_expression()}, super()',
      '${_maybe()}:${_maybe()}this${_maybe()}(${_expression()})',
      ' : this.${_name()}(${_expression()}, x: 1)',
      ' = D',
    ]);
    return '${_annotation()}const${_gap()}$name${_maybe()}(int p)$rest;';
  }
}
