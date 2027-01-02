// Every observed value is printed, so that two compilers can be compared line
// by line even where both pass.
// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print
@TestOn('browser')
library;

import 'package:test/test.dart';

void show(String label, Object? value) => print('$label: $value');

void main() {
  test('int and double are one type in the browser', () {
    const Object one = 1.0;
    show('1.0 is int', one is int);
    show('1.0 toString', 1.0);
    show('-0.0 toString', -0.0);
    const Object half = 1.5;
    show('1.5 is int', half is int);
    show('identical(1, 1.0)', identical(1, 1.0));
    show('0.1 + 0.2', 0.1 + 0.2);
    expect(one, isA<int>());
    expect(half, isNot(isA<int>()));
  });

  test('integers beyond 2^53', () {
    var big = 9007199254740992;
    show('2^53 + 1', big + 1);
    show('2^53 * 3', big * 3);
    show('2^63 as a double', 9.223372036854774e18 * 2);
    big = int.parse('12345678901234567890');
    show('parsed 20 digits', big);
    show('tryParse hex', int.tryParse('0x1fffffffffffff'));
    expect(9007199254740992 + 1, 9007199254740992);
  });

  test('bit operations are 32 bit', () {
    final values = <int>[1, -1, 0x80000000, 0x100000000, 1 << 31];
    for (final v in values) {
      show('$v & | ^ ~', '${v & 0xffffffff} ${v | 0} ${v ^ 5} ${~v}');
    }
    show('1 << 32', 1 << (values.length + 27));
    show('-8 >> 1', -8 >> 1);
    show('-8 >>> 1', -8 >>> 1);
    expect((-1) & 0xffffffff, 4294967295);
  });

  test('division, remainder, infinity and NaN', () {
    var zero = 0;
    zero = int.parse('$zero');
    show('1 / 0', 1 / zero);
    show('0 / 0', zero / zero);
    show('-7 ~/ 2', -7 ~/ 2);
    show('-7 % 2', -7 % 2);
    show('-7 remainder 2', (-7).remainder(2));
    expect(() => 1 ~/ zero, throwsUnsupportedError);
    expect((zero / zero).isNaN, isTrue);
  });

  test('BigInt keeps every digit', () {
    final f = List<int>.generate(
      30,
      (i) => i + 1,
    ).fold<BigInt>(BigInt.one, (a, b) => a * BigInt.from(b));
    show('30!', f);
    show('30! % 1e9+7', f % BigInt.from(1000000007));
    show('2^100 hex', BigInt.two.pow(100).toRadixString(16));
    expect(f.toString(), '265252859812191058636308480000000');
  });

  test('formatting of doubles', () {
    for (final v in <double>[1e21, 1e-7, 123456789.125, -2.5]) {
      show('$v', '${v.toStringAsFixed(2)} ${v.round()} ${v.truncate()}');
    }
    show('hash of 1 and 1.0 equal', 1.hashCode == 1.0.hashCode);
    expect(2.5.round(), 3);
  });
}
