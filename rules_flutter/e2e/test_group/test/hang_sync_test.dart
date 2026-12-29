import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sync hang', () {
    while (true) {}
  });
}
