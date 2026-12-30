import 'package:flutter_test/flutter_test.dart';
import 'package:test_group_modes/body.dart';

void main() {
  test('the first of two builds is in the program', () {
    expect(body(), 'plain');
  });
}
