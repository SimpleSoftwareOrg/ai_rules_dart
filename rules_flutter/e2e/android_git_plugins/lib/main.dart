import 'package:flutter/material.dart';
import 'package:git_alpha/git_alpha.dart';
import 'package:git_beta/git_beta.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final alpha = await GitAlpha.label() ?? 'none';
  final beta = await GitBeta.label() ?? 'none';
  runApp(MyApp(label: '$alpha + $beta'));
}

/// Root widget of the git-plugins e2e app.
class MyApp extends StatelessWidget {
  /// Creates the root widget displaying [label].
  const MyApp({required this.label, super.key});

  /// Combined plugin label.
  final String label;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Android Git Plugins',
      home: Scaffold(body: Center(child: Text(label))),
    );
  }
}
