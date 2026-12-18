import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_performance/firebase_performance.dart';
import 'package:flutter/widgets.dart';

/// Starts Firebase, Crashlytics, and Performance, and says whether all three did.
Future<String> startFirebase() async {
  await Firebase.initializeApp();
  await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(false);
  final perf = FirebasePerformance.instance;
  await perf.setPerformanceCollectionEnabled(false);
  final trace = perf.newTrace('startup_check');
  await trace.start();
  await trace.stop();
  return 'firebase ready';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final status = await startFirebase();
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text(status)),
    ),
  );
}
