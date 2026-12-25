import 'dart:io';

import 'package:big/a0.dart';
import 'package:big/a20.dart';
import 'package:test/test.dart';

void main() {
  test(
    'flavor',
    () => expect(
      flavor(),
      const String.fromEnvironment('flavor', defaultValue: 'none'),
    ),
  );
  test(
    'version',
    () => expect('${version()}', File('version.txt').readAsStringSync().trim()),
  );
  test('reach', () => expect(A0().v(2), isNonNegative));
}
