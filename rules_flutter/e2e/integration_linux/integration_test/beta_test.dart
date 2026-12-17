import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_linux/main.dart';
import 'package:integration_test/integration_test.dart';
import 'package:linux_greeting_plugin/linux_greeting_plugin.dart';

Future<void> main() async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('beta async main verifies Linux C++ plugin greeting', (
    tester,
  ) async {
    await tester.pumpWidget(const CounterApp());
    await tester.pumpAndSettle();

    final greeting = await const LinuxGreetingPlugin().getGreeting();
    expect(greeting, 'Hello from Linux C++ plugin!');
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey<String>('plugin_greeting')))
          .data,
      'Hello from Linux C++ plugin!',
    );
  });
}
