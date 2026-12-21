import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:test_libs/high_contrast.dart';

void main() {
  testWidgets('text meets the contrast guideline', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: HighContrastText(text: 'High contrast')),
    );
    await expectLater(tester, meetsGuideline(textContrastGuideline));
  });
}
