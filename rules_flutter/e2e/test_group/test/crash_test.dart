import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('crashes with SIGSEGV', () async {
    Process.killPid(pid, ProcessSignal.sigsegv);
    await Future<void>.delayed(const Duration(seconds: 5));
  });
}
