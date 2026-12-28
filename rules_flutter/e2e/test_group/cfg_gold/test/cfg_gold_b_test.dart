import 'package:flutter_test/flutter_test.dart';

import 'flutter_test_config.dart';

void main() {
  testWidgets('config goldenFileComparator wins in second file', (tester) async {
    expect(goldenFileComparator, isA<ConfigGoldenComparator>());
  });

  testWidgets('config mocks answer in second file', (tester) async {
    expect(await configChannel.invokeMethod<String>('get'), 'config');
    expect(await configSetUpChannel.invokeMethod<String>('get'), 'setUpAll');
    tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(configChannel, null)
      ..setMockMethodCallHandler(configSetUpChannel, null);
  });
}
