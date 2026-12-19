import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:android_agp812/main.dart';

// Runs on the emulator, in the debug APK built on Android Gradle plugin 8.12.0: the app starts, draws
// and answers a tap, and the `integration_test` plugin (an Android project of its own) reports the
// result.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the app built on Android Gradle plugin 8 runs', (tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('0'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
  });
}
