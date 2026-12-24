import 'package:test/test.dart';

import 'end_with_zero.dart';

// A failed case in a process that ends with 0 all the same.
void main() {
  test('fails and leaves an isolate behind', () async {
    await endWithZero();
    fail('expected');
  });
}
