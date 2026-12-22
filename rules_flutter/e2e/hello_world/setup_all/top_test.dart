// Fails on purpose: `//:setup_all_test` runs it and checks what ran.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() => throw StateError('top broke'));
  tearDownAll(() => print('ran: top tearDownAll'));
  test('a', () => print('ran: a'));
  group('g', () {
    test('b', () => print('ran: b'));
  });
}
