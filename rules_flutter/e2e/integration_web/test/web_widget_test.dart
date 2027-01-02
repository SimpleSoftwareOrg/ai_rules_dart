@TestOn('browser && !wasm')
library;

import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'flutter_test_config.dart';

@JS('navigator.userAgent')
external String get _userAgent;

void main() {
  testWidgets('a widget shows what the browser says', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => TextButton(
            onPressed: () => setState(() => taps++),
            child: Text('$taps of $_userAgent'),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextButton));
    await tester.pump();
    expect(find.textContaining(RegExp('^1 of .*Chrome')), findsOneWidget);
    expect(kIsWeb, isTrue);
  });

  test('runs inside flutter_test_config.dart', () {
    expect(configured, isTrue);
  });

  test('is skipped', () => fail('ran'), skip: 'with a reason');
}
