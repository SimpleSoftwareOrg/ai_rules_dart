// Order only: no test here waits for an amount of time.
// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print
@TestOn('browser')
library;

import 'dart:async';

import 'package:test/test.dart';

void show(String label, Object? value) => print('$label: $value');

void main() {
  test('microtasks run before timers', () async {
    final log = <String>[];
    final done = Completer<void>();
    Timer(Duration.zero, () {
      log.add('timer');
      done.complete();
    });
    unawaited(Future<void>(() => log.add('future')));
    scheduleMicrotask(() => log.add('microtask'));
    unawaited(Future<void>.value().then((_) => log.add('then')));
    log.add('sync');
    await done.future;
    await Future<void>(() {});
    show('order', log);
    expect(log.first, 'sync');
    expect(log.indexOf('microtask'), lessThan(log.indexOf('timer')));
  });

  test('a cancelled timer does not run', () async {
    var ran = false;
    final t = Timer(Duration.zero, () => ran = true);
    show('active', t.isActive);
    t.cancel();
    await Future<void>(() {});
    show('ran', ran);
    expect(ran, isFalse);
  });

  test('a periodic timer counts its ticks', () async {
    final done = Completer<void>();
    var n = 0;
    Timer.periodic(Duration.zero, (t) {
      n++;
      if (n == 3) {
        t.cancel();
        done.complete();
      }
    });
    await done.future;
    show('ticks', n);
    expect(n, 3);
  });

  test('async* and await for', () async {
    Stream<int> gen() async* {
      try {
        for (var i = 0; i < 5; i++) {
          yield i;
        }
      } finally {
        show('generator', 'closed');
      }
    }

    final seen = <int>[];
    await for (final i in gen()) {
      if (i == 3) break;
      seen.add(i);
    }
    show('seen', seen);
    expect(seen, [0, 1, 2]);
  });

  test('stream transforms and broadcast', () async {
    final c = StreamController<int>.broadcast();
    final a = c.stream.map((i) => i * 2).toList();
    final b = c.stream.where((i) => i.isOdd).toList();
    [1, 2, 3].forEach(c.add);
    await c.close();
    show('a', await a);
    show('b', await b);
    expect(await a, [2, 4, 6]);
  });

  test('errors reach the zone', () async {
    final caught = <String>[];
    final done = Completer<void>();
    runZonedGuarded(() {
      scheduleMicrotask(() => throw StateError('in a microtask'));
      Timer(Duration.zero, () {
        done.complete();
        throw StateError('in a timer');
      });
    }, (e, s) => caught.add('$e'));
    await done.future;
    await Future<void>(() {});
    show('caught', caught);
    expect(caught, hasLength(2));
  });

  test('Future.wait and any', () async {
    final all = await Future.wait([
      for (var i = 0; i < 3; i++) Future<int>.value(i),
    ]);
    show('wait', all);
    final first = await Future.any([
      Future<String>(() => 'timer'),
      Future<String>.microtask(() => 'microtask'),
    ]);
    show('any', first);
    await expectLater(
      Future<int>.error(ArgumentError('no')),
      throwsArgumentError,
    );
  });
}
