import 'dart:typed_data';

import 'package:test/test.dart';

import 'api_signatures.dart';
import 'primary_const.dart';

void main() {
  final signature = Uint8List(16);
  List<int>? complete(String content) =>
      completeApiSignature(signature, content);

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

  test('covers nothing a body edit changes', () {
    const before = 'class const C() { final int a = 1; int m() => 1; }';
    expect(complete(before.replaceFirst('=> 1', '=> 2')), complete(before));
  });

  test('leaves the signature of any other file alone', () {
    for (final content in [
      '',
      'class',
      'class const',
      'class C { const C(); final int a = 1; }',
      'class C() { final int a = 1; }',
      'class const C(final int a);',
      'class const C() { final a = 1; }',
      'class const C() { static final int a = 1; }',
      'class const C() { final int a; this : a = 1; }',
      'enum const C() { c; final int a = 1; }',
      '// a class const\nint a = 1;',
    ]) {
      expect(complete(content), isNull, reason: content);
    }
  });
}
