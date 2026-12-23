/// Keeps the CPU busy until the driver of `:cpu_samples_test` ends it.
library;

import 'dart:async';
import 'dart:developer';

import 'package:test_api/backend.dart';

void main() {
  test('works until it is told to finish', () async {
    var finished = false;
    registerExtension('ext.debug_run.finish', (method, parameters) async {
      finished = true;
      return ServiceExtensionResponse.result('{}');
    });
    var sum = 0;
    while (!finished) {
      for (var i = 0; i < 100000; i++) {
        sum += i.toString().length;
      }
      await Future<void>.delayed(Duration.zero);
    }
    if (sum == 0) throw StateError('no work was done');
  });
}
