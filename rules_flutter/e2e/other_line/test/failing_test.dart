import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:other_line/main.dart';

void main() {
  testWidgets('fails on purpose', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('2'), findsOneWidget);
  });
}
