import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

class _MainHttpOverrides extends HttpOverrides {}

void main() {
  HttpOverrides.global = _MainHttpOverrides();

  testWidgets('should be refused because main sets HttpOverrides.global', (
    tester,
  ) async {
    expect(
      HttpOverrides.current?.runtimeType.toString(),
      '_MainHttpOverrides',
    );
  });
}
