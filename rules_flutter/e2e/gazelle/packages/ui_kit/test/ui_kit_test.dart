import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';
import 'package:ui_kit/ui_kit.dart';

void main() {
  testWidgets('CounterBadge shows formatted counter label', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: CounterBadge(counter: SharedCounter(5))),
      ),
    );
    expect(find.text('counter/5'), findsOneWidget);
  });
}
