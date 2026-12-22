// Fails on purpose: `//:setup_all_test` runs it and checks what ran.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('failing setUpAll', () {
    setUpAll(() => throw StateError('setUpAll broke'));
    tearDownAll(() => print('ran: failing setUpAll tearDownAll'));
    test('first', () => print('ran: first'));
    testWidgets('second', (tester) async => print('ran: second'));
    group('inner', () {
      setUpAll(() => print('ran: inner setUpAll'));
      tearDownAll(() => print('ran: inner tearDownAll'));
      test('third', () => print('ran: third'));
    });
  });
  group('passing setUpAll', () {
    var setUps = 0;
    setUpAll(() => print('ran: passing setUpAll ${++setUps}'));
    test('one', () => expect(setUps, 1));
    test('two', () => expect(setUps, 1));
  });
  group('failing tearDownAll', () {
    tearDownAll(() => throw StateError('tearDownAll broke'));
    test('kept', () => print('ran: kept'));
  });
  group('outer', () {
    setUpAll(() => print('ran: outer setUpAll'));
    group('failing inner', () {
      setUpAll(() => throw StateError('inner broke'));
      test('skipped by inner', () => print('ran: skipped by inner'));
    });
    test('beside', () => print('ran: beside'));
  });
  group('skipped', () {
    setUpAll(() => throw StateError('setUpAll of a skipped group'));
    tearDownAll(() => print('ran: skipped tearDownAll'));
    test('one', () => print('ran: skipped one'));
    group('inner', () {
      setUpAll(() => print('ran: skipped inner setUpAll'));
      test('two', () => print('ran: skipped two'));
    });
  }, skip: 'not now');
  test('last', () => print('ran: last'));
}
