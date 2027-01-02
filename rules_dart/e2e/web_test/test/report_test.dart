@TestOn('browser')
library;

import 'dart:async';

import 'package:test/test.dart';
import 'package:web_test/faults.dart';

void main() {
  final over = Completer<void>();

  test('is over before its error', () {
    unawaited(over.future.then((_) => deepFault(2)));
  });
  test('waits for the error of another test', () async {
    over.complete();
    await pumpEventQueue();
  });
  test('is skipped', () => fail('runs'), skip: 'not today');
  group('a group whose setUpAll fails', () {
    setUpAll(() => deepFault(1));
    test('does not run', () {});
  });
  group('a group', () {
    tearDown(() => expect('tearDown', 'fails'));
    test('passes before its tearDown', () {});
  });
}
