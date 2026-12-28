import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('needs a mock and sets none', () async {
    const channel = MethodChannel('group/shared');
    expect(await channel.invokeMethod<String>('get'), 'mock');
  });
}
