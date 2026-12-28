import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('sets a mock and leaves it', (tester) async {
    const channel = MethodChannel('group/shared');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => 'mock',
    );
    expect(await channel.invokeMethod<String>('get'), 'mock');
  });
}
