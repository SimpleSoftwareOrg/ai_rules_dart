import 'dart:async';

import 'package:alchemist/alchemist.dart';
import 'package:flutter/material.dart';

void main() {
  unawaited(
    goldenTest(
      'renders the blue box',
      fileName: 'alchemist_golden',
      builder: () => GoldenTestGroup(
        children: <Widget>[
          GoldenTestScenario(
            name: 'box',
            child: const SizedBox(
              width: 48,
              height: 48,
              child: ColoredBox(color: Color(0xFF2196F3)),
            ),
          ),
        ],
      ),
    ),
  );
}
