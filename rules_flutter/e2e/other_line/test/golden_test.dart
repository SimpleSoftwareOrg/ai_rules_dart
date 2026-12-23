import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// One colour, no text and no slanted edge: every host renders the same pixels.
Widget _box(Color color) => Center(
  child: RepaintBoundary(
    child: SizedBox.square(dimension: 64, child: ColoredBox(color: color)),
  ),
);

void main() {
  testWidgets('a golden matches', (tester) async {
    await tester.pumpWidget(_box(const Color(0xFF2196F3)));
    await expectLater(
      find.byType(RepaintBoundary),
      matchesGoldenFile('goldens/box.png'),
    );
  });

  testWidgets('another colour does not', (tester) async {
    await tester.pumpWidget(_box(const Color(0xFF2196F4)));
    await expectLater(
      find.byType(RepaintBoundary),
      matchesGoldenFile('goldens/box.png'),
    );
    expect(tester.takeException().toString(), contains('Pixel test failed'));
  });
}
