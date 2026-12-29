import 'package:flutter_test/flutter_test.dart';

void main() {
  test('waits and passes', () async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(1, 1);
  });
}
