/// Runs under both targets of this package: `dart_test.yaml`'s `slow` tag
/// skips the slow case when applied, stays reported by default, and the flaky
/// case fails on its first attempt and passes on its retry.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

var _attempt = 0;

void main() {
  testWidgets('slow widget test', (tester) async {
    await tester.pumpWidget(const SizedBox());
  }, tags: ['slow']);

  testWidgets('untagged widget test', (tester) async {
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('flaky widget test', (tester) async {
    _attempt++;
    expect(
      _attempt,
      2,
      reason: 'fails on its first attempt and passes on its second',
    );
    await tester.pumpWidget(const SizedBox());
  }, retry: 2);
}
