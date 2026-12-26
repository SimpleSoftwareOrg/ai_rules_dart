import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only skipped', () => fail('must not run'), skip: true);
}
