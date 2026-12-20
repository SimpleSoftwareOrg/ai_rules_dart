import 'package:flutter_app/logic.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('formatBanner trims the greeting and appends the count', () {
    expect(formatBanner('  Hello!\n', 3), 'Hello! (3)');
  });
}
