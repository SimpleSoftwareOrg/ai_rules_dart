@TestOn('browser')
library;

import 'package:test/test.dart';
import 'package:web_test/host.dart';

void main() {
  test('takes the branch of the browser', () {
    expect(host(), 'browser');
    expect(const bool.fromEnvironment('dart.library.js_interop'), isTrue);
    expect(const bool.fromEnvironment('dart.library.io'), isFalse);
  });
}
