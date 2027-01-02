// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print
// ignore_for_file: avoid_catching_errors
// ignore_for_file: empty_container_bodies
// ignore_for_file: unnecessary_type_name_in_constructor
@TestOn('browser')
library;

import 'package:test/test.dart';

void show(String label, Object? value) => print('$label: $value');

sealed class Shape {}

final class Square extends Shape {}

final class Circle extends Shape {}

class Box<T> {
  Box(this.value);

  T value;
}

mixin Loud {
  String shout() => 'LOUD';
}

class Dog with Loud {}

void main() {
  test('generic type checks', () {
    const Object ints = <int>[1];
    show('List<int> is List<num>', ints is List<num>);
    show('List<int> is List<String>', ints is List<String>);
    show('Box<int>', Box<int>(1).runtimeType);
    show('list runtimeType', ints.runtimeType);
    expect(ints, isA<List<num>>());
  });

  test('a failed cast says what it was', () {
    const Object text = 'x';
    try {
      text as int;
      fail('the cast must throw');
    } on TypeError catch (e) {
      show('cast', e);
    }
    expect(() => text as Shape, throwsA(isA<TypeError>()));
  });

  test('a covariant write is checked', () {
    final Box<num> box = Box<int>(1);
    expect(() => box.value = 1.5, throwsA(isA<TypeError>()));
    show('value after', box.value);
  });

  test('function types, records and null', () {
    int twice(int v) => v * 2;
    final Object f = twice;
    show('is int Function(int)', f is int Function(int));
    show('is String Function(int)', f is String Function(int));
    const Object r = (1, name: 'n');
    show('record', r);
    show('record is (int, {String name})', r is (int, {String name}));
    const Object? nothing = null;
    show('null is int?', nothing is int?);
    expect(f, isNot(isA<void Function(String)>()));
  });

  test('sealed classes and mixins', () {
    String name(Shape s) => switch (s) {
      Square() => 'square',
      Circle() => 'circle',
    };
    show('shapes', [name(Square()), name(Circle())]);
    show('dog', Dog().shout());
    final pet = int.parse('1') == 1 ? Dog() : 0;
    expect(pet, isA<Loud>());
  });

  test('type literals and toString of types', () {
    show('int', int);
    show('List<Map<String, int?>>', <Map<String, int?>>[].runtimeType);
    show('T of a generic function', typeName<Box<Square>>());
    expect(typeName<int>(), 'int');
  });
}

String typeName<T>() => '$T';
