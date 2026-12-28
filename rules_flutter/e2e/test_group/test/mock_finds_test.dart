import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('finds no mock of another file', () async {
    expect(binding.defaultBinaryMessenger.allMessagesHandler, isNull);
    for (final name in ['group/own', 'group/left']) {
      await expectLater(
        MethodChannel(name).invokeMethod<String>('get'),
        throwsA(isA<MissingPluginException>()),
      );
    }
  });

  testWidgets('finds the assets of the test', (tester) async {
    await tester.runAsync(() => rootBundle.load('AssetManifest.bin'));
  });
}
