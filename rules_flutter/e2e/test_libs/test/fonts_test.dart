import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:test_libs/test_support.dart';

void main() {
  testWidgets('flutter_test_config loads bundled fonts and enables leaks', (
    tester,
  ) async {
    expect(fontsLoadedByTestConfig, isTrue);
    expect(LeakTesting.enabled, isTrue);
    final manifestJson = await tester.runAsync(
      () => rootBundle.loadString('FontManifest.json'),
    );
    final manifest = jsonDecode(manifestJson!) as List<dynamic>;
    final families = manifest
        .cast<Map<String, dynamic>>()
        .map((entry) => entry['family'])
        .toList();
    expect(families, contains('MaterialIcons'));
  });
}
