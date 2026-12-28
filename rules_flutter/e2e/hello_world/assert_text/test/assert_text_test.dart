import 'dart:io';

import 'package:assert_text/checks.dart';
import 'package:flutter_test/flutter_test.dart';

/// The message and the stack of the `assert` that [body] fails.
(String, String) _failure(void Function() body) {
  try {
    body();
    // ignore: avoid_catching_errors, a failed assert is what the test wants
  } on AssertionError catch (e, stack) {
    return ('$e', '$stack');
  }
  fail('no assert failed');
}

void main() {
  test('a failed assert of a package names file, line and column', () {
    final (message, stack) = _failure(() => needDigit(12));
    final condition = Platform.environment['EMBED_TEST_SOURCES'] == 'true'
        ? 'n >= 0 && n < 10'
        : '<optimized out>';
    expect(
      message,
      "'package:assert_text/checks.dart': Failed assertion: line 4 pos 10: "
      "'$condition': is not true.",
    );
    expect(stack, contains('package:assert_text/checks.dart:4:10'));
  });
}
