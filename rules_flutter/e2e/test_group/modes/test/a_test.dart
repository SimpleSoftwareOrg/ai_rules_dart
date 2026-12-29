import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:test_group_modes/version.dart';

void main() {
  test('a compiles against the library as it is now', () {
    expect('${version()}', File('version.txt').readAsStringSync().trim());
  });
}
