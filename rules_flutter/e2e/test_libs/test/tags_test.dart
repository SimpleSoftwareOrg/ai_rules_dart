import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('slow case', () {
    if (Platform.environment['FLUTTER_TEST_EXCLUDE_TAGS'] == 'slow') {
      fail('slow case ran despite FLUTTER_TEST_EXCLUDE_TAGS=slow');
    }
    expect(1 + 1, 2);
  }, tags: ['slow']);

  test('fast case', () {
    if (Platform.environment['FLUTTER_TEST_TAGS'] == 'slow' ||
        Platform.environment['TESTBRIDGE_TEST_ONLY'] == 'slow') {
      fail('fast case ran despite a selection that excludes it');
    }
    expect(2 + 2, 4);
  });
}
