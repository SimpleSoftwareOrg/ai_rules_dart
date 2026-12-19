import 'package:flutter/material.dart';

void main() {
  runApp(const VersionAllApp());
}

/// Minimal Flutter app used by e2e/version_all to verify version propagation.
class VersionAllApp extends StatelessWidget {
  /// Creates the root widget.
  const VersionAllApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      home: Scaffold(body: Center(child: Text('version_all'))),
    );
  }
}
