@Tags(['slow'])
library;

import 'package:test/test.dart';

void main() {
  test('is excluded by its tag', () => fail('ran'));
}
