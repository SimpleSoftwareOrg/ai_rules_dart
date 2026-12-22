// `//:setup_all_test` runs it: it passes, as under `flutter test`, and the
// error that arrives after everything had ended is in the log.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('arms', () {
    Timer.run(() => throw StateError('after the file'));
  });
}
