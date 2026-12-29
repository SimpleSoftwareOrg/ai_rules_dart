import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Two equal constant widgets are one object, unless the test tracks where
/// each was created. What the test says decides, and the setting if it says
/// nothing.
void main() {
  test('tracks widget creation as it says', () {
    final bool tracks = switch (Platform.environment['SAYS']) {
      'True' => true,
      'False' => false,
      _ => Platform.environment['SETTING'] == 'on',
    };
    const first = SizedBox(width: 1);
    const second = SizedBox(width: 1);
    expect(identical(first, second), !tracks);
  });
}
