import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:test_group_modes/deep.dart';

void main() {
  test(
    'a library of another mode below another one is the one of this build',
    () {
      final version = int.parse(File('version.txt').readAsStringSync().trim());
      expect('$twice $fourfold', '${2 * version} ${4 * version}');
    },
  );
}
