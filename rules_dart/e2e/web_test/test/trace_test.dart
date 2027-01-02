@TestOn('browser')
library;

import 'package:test/test.dart';
import 'package:web_test/faults.dart';

void helper() => expect(1, 2);

void main() {
  test('fails in a helper', helper);
  test('throws in a library', () => deepFault(3));
  test('fails after a wait', () async {
    await Future<void>.value();
    throw ArgumentError('later');
  });
  test('asserts', () {
    assert(1 == 2, 'one is not two');
  });
  test('passes', () {});
}
