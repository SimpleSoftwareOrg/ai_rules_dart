@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:test/test.dart';
import 'package:web/web.dart';

/// How many files whose name ends in [end] the page has asked for.
int _loaded(String end) => window.performance
    .getEntriesByType('resource')
    .toDart
    .where((entry) => Uri.parse(entry.name).path.endsWith(end))
    .length;

/// Parsing source maps is a large part of what a small test costs, so a test
/// that passes must not ask for any.
void main() {
  setUpAll(() {
    expect(_loaded('/dart_sdk.js'), 1, reason: 'the page lists its files');
    expect(_loaded('.map'), 0, reason: 'nothing has failed yet');
  });

  group('a group', () {
    test('a stack trace that is read loads them', () {
      expect(_loaded('.map'), 0);
      expect('${StackTrace.current}', contains('maps_test.dart'));
      expect(_loaded('.map'), greaterThan(0));
    });
  });
}
