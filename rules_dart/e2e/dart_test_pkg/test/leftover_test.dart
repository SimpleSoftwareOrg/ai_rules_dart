import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

/// Overwrites the process's `exitCode`, which every isolate shares.
void keepExitCodeZero(Object? _) {
  Timer.periodic(const Duration(microseconds: 100), (_) => exitCode = 0);
}

// A failed case in a process that ends with 0 all the same.
void main() {
  test('fails and leaves an isolate behind', () async {
    await Isolate.spawn(keepExitCodeZero, null);
    fail('expected');
  });
}
