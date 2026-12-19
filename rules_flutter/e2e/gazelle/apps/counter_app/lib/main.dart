import 'package:core/core.dart';
import 'package:device_badge/device_badge.dart';
import 'package:flutter/material.dart';
import 'package:outside_pkg/outside_pkg.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_widgets/shared_widgets.dart';
import 'package:ui_kit/ui_kit.dart';

Future<int> loadSavedCount() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getInt('count') ?? 0;
}

class CounterScreen extends StatelessWidget {
  const CounterScreen({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final counter = SharedCounter(count);
    return MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            CounterBadge(counter: counter),
            SharedTag(counter: counter),
            Text(formatCounterLabel(count)),
            Text(outsideGreeting()),
            Text(deviceBadgeLabel()),
          ],
        ),
      ),
    );
  }
}

void main() {
  runApp(const CounterScreen(count: 1));
}
