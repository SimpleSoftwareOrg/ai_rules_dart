import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const own = MethodChannel('group/own');
const left = MethodChannel('group/left');

TestDefaultBinaryMessenger get messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  messenger.setMockMethodCallHandler(own, (_) async => 'own');

  testWidgets('a mock set in main() answers', (tester) async {
    expect(await own.invokeMethod<String>('get'), 'own');
  });

  test('leaves mocks behind', () async {
    messenger.setMockMethodCallHandler(left, (_) async => 'left');
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    expect(await left.invokeMethod<String>('get'), 'left');
    messenger.allMessagesHandler = (_, _, _) async => null;
  });
}
