import 'package:device_badge/device_badge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('deviceBadgeLabel returns plugin tag', () {
    expect(deviceBadgeLabel(), 'badge-plugin');
  });
}
