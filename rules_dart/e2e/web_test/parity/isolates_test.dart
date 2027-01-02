// A browser has no isolates: what a test sees when it asks for one.
// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print, avoid_catching_errors
@TestOn('browser')
library;

import 'dart:isolate';

import 'package:test/test.dart';

void show(String label, Object? value) => print('$label: $value');

void main() {
  test('Isolate.run is not supported', () async {
    try {
      await Isolate.run(() => 1);
      fail('a browser must refuse');
    } on UnsupportedError catch (e) {
      show('run', e.message);
    }
  });

  test('a ReceivePort', () {
    try {
      final port = ReceivePort();
      show('port', 'made');
      port.close();
    } on UnsupportedError catch (e) {
      show('port', e.message);
    }
  });

  test('Isolate.current', () {
    try {
      show('name', Isolate.current.debugName);
    } on UnsupportedError catch (e) {
      show('current', e.message);
    }
  });
}
