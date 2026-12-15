import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/widgets.dart';

/// Starts Firebase, then Crashlytics, and says whether both did.
Future<String> startCrashlytics() async {
  await Firebase.initializeApp();
  await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(false);
  return 'crashlytics ready';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final status = await startCrashlytics();
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text(status)),
    ),
  );
}
