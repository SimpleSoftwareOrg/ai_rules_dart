import 'dart:async';

/// What `flutter_test_config.dart` set up before the tests of this folder.
bool configured = false;

/// Runs [testMain] after the setup of this folder.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  configured = true;
  await testMain();
}
