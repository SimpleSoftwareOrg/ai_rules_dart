import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('finds nothing', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('1')));
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('compares a golden file', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('1')));
    await expectLater(find.byType(Text), matchesGoldenFile('one.png'));
  });
}
