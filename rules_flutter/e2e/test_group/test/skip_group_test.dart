import 'package:flutter_test/flutter_test.dart';

void main() {
  group('skipped group', () {
    test('inside skipped group', () => fail('must not run'));
  }, skip: 'whole group skipped');
}
