import 'package:flutter/material.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('renders localized strings, asset text, and increments count', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ExampleApp());
    await tester.pumpAndSettle();

    expect(find.text('Flutter Example'), findsOneWidget);
    expect(find.text('Count: 0'), findsOneWidget);
    expect(find.text('Hello from bundled Flutter assets! (0)'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();

    expect(find.text('Count: 1'), findsOneWidget);
    expect(find.text('Hello from bundled Flutter assets! (1)'), findsOneWidget);
  });
}
