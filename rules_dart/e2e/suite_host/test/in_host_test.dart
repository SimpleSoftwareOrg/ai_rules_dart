import 'dart:io';

import 'package:test/test.dart';

// The launcher puts a link to the test's own kernel beside the host's. The rules
// build no host on Windows.
void main() {
  test('runs in the suite host only where it can', () {
    final kernel = File('${Platform.script.toFilePath()}.suite');
    expect(
      kernel.existsSync(),
      Platform.environment['IN_SUITE_HOST'] == 'yes' && !Platform.isWindows,
    );
  });
}
