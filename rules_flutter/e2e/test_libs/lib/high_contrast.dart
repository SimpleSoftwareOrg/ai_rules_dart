import 'package:flutter/material.dart';

/// White background and black text, which meet the WCAG contrast guideline.
class HighContrastText extends StatelessWidget {
  /// Creates high-contrast text with [text].
  const new({required this.text, super.key});

  /// Text rendered in black on white.
  final String text;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFFFFFFFF),
      child: Center(
        child: Text(
          text,
          style: const TextStyle(color: Color(0xFF000000), fontSize: 24),
        ),
      ),
    );
  }
}
