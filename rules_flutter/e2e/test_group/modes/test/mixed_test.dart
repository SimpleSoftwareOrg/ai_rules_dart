import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:test_group_modes/other.dart';

void main() {
  test('a library of another mode is the one of this build', () {
    final expected = int.parse(File('version.txt').readAsStringSync().trim());
    expect(twice(), 2 * expected);
  });
}
