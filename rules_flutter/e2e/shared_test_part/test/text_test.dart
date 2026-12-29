import 'dart:io';

import 'package:big/a20.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a failed assert in the shared part quotes its condition on request', () {
    final embedded = Platform.environment['EMBED_TEST_SOURCES'] == 'true';
    expect(
      failedAssert(1),
      contains(embedded ? "'n == 42'" : "'<optimized out>'"),
    );
  });
}
