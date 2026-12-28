import 'package:flutter_test/flutter_test.dart';

import 'flutter_test_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
      .setMockMethodCallHandler(configSetUpChannel, (_) async => 'main');

  // `setUpAll` of flutter_test_config.dart runs later and wins.
  testWidgets('expects the mock of main()', (tester) async {
    expect(await configSetUpChannel.invokeMethod<String>('get'), 'main');
  });
}
