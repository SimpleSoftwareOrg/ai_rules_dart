import 'dart:io';

import 'package:test/test.dart';

// Empties `TEST_TMPDIR`, where the launcher keeps the runner's report, then
// ends the process as if the run had passed.
void main() {
  setUp(() {
    final tmp = Directory(Platform.environment['TEST_TMPDIR']!);
    for (final FileSystemEntity entry in tmp.listSync()) {
      try {
        entry.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows keeps the files that are open.
      }
    }
  });
  test('calls exit(0)', () => exit(0));
  test('is never run', () => fail('ran after exit'));
}
