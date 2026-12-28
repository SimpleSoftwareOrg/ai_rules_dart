import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

class ConfigBinding extends AutomatedTestWidgetsFlutterBinding {}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  ConfigBinding();
  await testMain();
}
