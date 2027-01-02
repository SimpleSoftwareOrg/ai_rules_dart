@TestOn('browser')
library;

import 'dart:async';

import 'package:test/test.dart';

void main() {
  test('runs microtasks before timers', () async {
    final order = <String>[];
    final timer = Completer<void>();
    Timer.run(() {
      order.add('timer');
      timer.complete();
    });
    scheduleMicrotask(() => order.add('microtask'));
    await timer.future;
    expect(order, ['microtask', 'timer']);
  });

  test('reads a stream', () async {
    expect(await Stream.fromIterable([1, 2, 3]).toList(), [1, 2, 3]);
  });
}
