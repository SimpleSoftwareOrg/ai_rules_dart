import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('fails for another reason', (tester) async {
    expect(1, 2);
    await tester.pumpWidget(
      const Center(
        child: SizedBox(
          width: 64,
          height: 64,
          child: ColoredBox(color: Color(0xFF2196F3)),
        ),
      ),
    );
    await expectLater(
      find.byType(ColoredBox),
      matchesGoldenFile('goldens/failing.png'),
    );
  });
}
