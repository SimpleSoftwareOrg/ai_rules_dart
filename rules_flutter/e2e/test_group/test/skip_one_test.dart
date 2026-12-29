import 'package:flutter_test/flutter_test.dart';

void main() {
  test('runs', () => expect(1, 1));
  test('skipped case', () => fail('must not run'), skip: 'not today');
}
