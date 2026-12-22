// Fails on purpose: `//:setup_all_test` runs it and checks which case each
// error that arrives late is filed against.
// ignore_for_file: avoid_print
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

final _armed = <Completer<void>>[];

/// Throws in the caller's zone, once [_fire] says so.
void _arm() {
  final go = Completer<void>();
  _armed.add(go);
  unawaited(go.future.then((_) => throw StateError('late')));
}

/// Returns after the armed error has been thrown.
Future<void> _fire() async {
  _armed.removeLast().complete();
  await Future<void>.delayed(Duration.zero);
}

void main() {
  // An error of no test.
  Timer(Duration.zero, () => throw StateError('outside'));

  group('setUpAll', () {
    setUpAll(_arm);
    test('waits', () async {
      await _fire();
      print('ran: setUpAll');
    });
  });
  group('test', () {
    test('arms', _arm);
    test('waits', () async {
      await _fire();
      print('ran: test');
    });
  });
  group('same name', () {
    test('arms', _arm);
    test('arms', () {});
    test('waits', () async {
      await _fire();
      print('ran: same name');
    });
  });
  group('setUp', () {
    group('inner', () {
      setUp(_arm);
      test('arms', () {});
    });
    test('waits', () async {
      await _fire();
      print('ran: setUp');
    });
  });
  group('tearDown', () {
    group('inner', () {
      tearDown(_arm);
      test('arms', () {});
    });
    test('waits', () async {
      await _fire();
      print('ran: tearDown');
    });
  });
  group('tearDownAll', () {
    group('inner', () {
      tearDownAll(_arm);
      test('arms', () {});
    });
    test('waits', () async {
      await _fire();
      print('ran: tearDownAll');
    });
  });
  group('testWidgets', () {
    testWidgets('arms', (tester) async {
      await tester.runAsync(() async => _arm());
    });
    testWidgets('waits', (tester) async {
      await tester.runAsync(_fire);
      print('ran: testWidgets');
    });
  });
  group('last', () {
    tearDownAll(_fire);
    test('arms', _arm);
  });
}
