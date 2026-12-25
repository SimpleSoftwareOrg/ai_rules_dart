import 'dart:io';

import 'package:test/test.dart';
import 'package:wrapper/wrapper.dart';

void main() {
  test(
    'flavor',
    () => expect(
      wrapperFlavor(),
      const String.fromEnvironment('flavor', defaultValue: 'none'),
    ),
  );
  test(
    'version',
    () => expect(
      '${wrapperVersion()}',
      File('version.txt').readAsStringSync().trim(),
    ),
  );
  test('reach', () => expect(wrapperReach(), isNonNegative));
}
