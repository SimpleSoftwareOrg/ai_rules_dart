import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a golden is found beside the test', (tester) async {
    // One colour, no text, no slanted edge: every host renders the same pixels.
    await tester.pumpWidget(
      const Center(
        child: RepaintBoundary(
          child: SizedBox.square(
            dimension: 64,
            child: ColoredBox(color: Color(0xFF2196F3)),
          ),
        ),
      ),
    );
    await expectLater(
      find.byType(RepaintBoundary),
      matchesGoldenFile('goldens/box.png'),
    );
  });

  test('a data file is found from the project directory', () {
    expect(File('test/goldens/box.png').existsSync(), isTrue);
  });
}
