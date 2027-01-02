@Skip('the whole file')
library;

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('never runs', () => fail('ran'));
}
