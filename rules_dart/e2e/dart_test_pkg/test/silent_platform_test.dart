@TestOn('browser')
library;

import 'package:test/test.dart';

void main() {
  test('is never loaded on the VM', () => fail('ran'));
}
