import 'package:android_crashlytics/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Firebase starts the Crashlytics SDK with the app (its content provider); the SDK reads the
  // mapping file id the build wrote (the APK tests check the string itself).
  testWidgets('Firebase and Crashlytics start', (tester) async {
    expect(await startCrashlytics(), 'crashlytics ready');
  });
}
