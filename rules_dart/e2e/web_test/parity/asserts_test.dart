// `dart_web_test` compiles with asserts on.
// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print
// ignore_for_file: avoid_catching_errors
// ignore_for_file: unnecessary_type_name_in_constructor
@TestOn('browser')
library;

import 'package:test/test.dart';

void show(String label, Object? value) => print('$label: $value');

class Positive {
  const Positive(this.v) : assert(v > 0, 'v must be positive');

  final int v;
}

void main() {
  test('asserts are on', () {
    var ran = false;
    assert(() {
      return ran = true;
    }(), 'never fails');
    show('ran', ran);
    expect(ran, isTrue);
  });

  test('a failed assert has its message', () {
    final n = int.parse('0');
    try {
      assert(n > 0, 'n was $n');
      fail('the assert must fail');
    } on AssertionError catch (e) {
      show('message', e.message);
      show('text holds message', '$e'.contains('n was 0'));
    }
  });

  test('an assert in a const constructor', () {
    expect(() => Positive(int.parse('-1')), throwsA(isA<AssertionError>()));
    show('positive', Positive(int.parse('1')).v);
  });

  test('an assert that fails inside a closure', () {
    final n = int.parse('2');
    expect(() {
      assert(n == 3, 'n is not 3');
    }, throwsA(isA<AssertionError>()));
  });
}
