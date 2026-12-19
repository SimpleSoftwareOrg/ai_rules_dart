import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'config_marker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('flutter_test_config.dart wraps the test', () {
    expect(configuredBy, 'test/flutter_test_config.dart');
  });

  test("pubspec assets and NOTICES are available in the test's bundle", () async {
    expect(
      await rootBundle.loadString('assets/shared_greeting.txt'),
      'hello from shared asset\n',
    );
    final ByteData data = await rootBundle.load('NOTICES.Z');
    final String notices = utf8.decode(gzip.decode(data.buffer.asUint8List()));
    expect(
      notices,
      contains('counter\n\nThe licence of the stock_dev_loop example project.'),
    );
  });
}
