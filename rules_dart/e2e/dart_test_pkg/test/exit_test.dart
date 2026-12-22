import 'dart:io';

import 'package:test/test.dart';

// The run ends inside the first case, so the target must fail although the exit
// code is 0.
void main() {
  test('calls exit(0)', () => exit(0));
  test('is never run', () => fail('ran after exit'));
}
