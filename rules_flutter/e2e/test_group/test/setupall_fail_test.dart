import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() {
    throw StateError('setupAll boom');
  });

  test('never runs after failing setUpAll', () {
    expect(1, 1);
  });
}
