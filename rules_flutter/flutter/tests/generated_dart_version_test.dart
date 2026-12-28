import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// Dart files the rules write start with `GENERATED_DART_VERSION`, the first
/// argument; in a template a placeholder stands for it.
void main(List<String> args) {
  final runfiles = Runfiles.create();
  for (final String path in args.skip(1)) {
    test('$path names its language version', () {
      final String line = path.endsWith('.tpl') ? '{dart_version}' : args[0];
      final List<String> lines = File(
        runfiles.rlocation(path),
      ).readAsLinesSync();
      expect(lines.first, line);
    });
  }
}
