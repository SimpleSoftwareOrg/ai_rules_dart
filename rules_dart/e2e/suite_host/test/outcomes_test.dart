import 'dart:async';
import 'dart:isolate';

import 'package:test/test.dart';

int _starts = 0;

// Both paths must report the same for each of these.
void main() {
  setUpAll(() => _starts++);
  tearDownAll(() => print('started $_starts times'));

  test('passes', () => expect(_starts, 1));
  test('fails after an await', () async {
    await Future<void>.delayed(Duration.zero);
    expect(_starts, 2);
  });
  test('throws', () => throw StateError('thrown in a case'));
  test('throws in its zone', () async {
    Timer.run(() => throw StateError('thrown too late'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
  test('checks asserts', () {
    expect(() {
      assert(_starts == 2, 'on');
    }, throwsA(isA<AssertionError>()));
  });
  test('runs an isolate', () async {
    expect(await Isolate.run(() => _starts + 41), 41);
  });
  test('is skipped', () => fail('ran'), skip: 'on purpose');
}
