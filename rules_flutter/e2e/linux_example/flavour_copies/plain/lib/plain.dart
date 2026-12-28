import 'package:flutter/material.dart';

/// A widget that reads nothing of the app's environment.
class PlainLabel extends StatelessWidget {
  /// Creates it.
  const PlainLabel({super.key});

  @override
  Widget build(BuildContext context) => const Text('plain');
}
