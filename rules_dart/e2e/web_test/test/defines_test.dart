@TestOn('browser')
library;

import 'package:test/test.dart';
import 'package:web_test/greeting.dart';

void main() {
  test('a define reaches the test and the libraries below it', () {
    expect(const String.fromEnvironment('greeting'), 'hello');
    expect(greeting, 'hello');
  });
}
