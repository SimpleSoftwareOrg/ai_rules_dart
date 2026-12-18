import 'package:android_crashlytics/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Firebase starts Crashlytics and Performance with the app (content provider); Crashlytics reads
  // the mapping file id the build wrote, and Performance runs Dart traces without the Gradle plugin.
  testWidgets('Firebase Crashlytics and Performance start', (tester) async {
    expect(await startFirebase(), 'firebase ready');
  });
}
