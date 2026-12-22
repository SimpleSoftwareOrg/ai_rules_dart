import 'dart:async';

import 'package:test/test.dart';

// The case is declared after `main` returned, so no run has it.
void main() {
  unawaited(
    Future<void>.delayed(
      const Duration(milliseconds: 50),
      () => test('is declared too late', () => fail('ran')),
    ),
  );
}
