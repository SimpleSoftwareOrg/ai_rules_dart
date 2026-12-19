/// Verifies Dart environment defines reach the compiled test:
/// - the target's `defines` attr,
/// - the `--@rules_flutter//flutter:extra_dart_defines` flag (set in this
///   workspace's .bazelrc),
/// - flag-beats-attr precedence on a key collision,
/// - the SDK's version, which `flutter test` passes and `FlutterVersion`
///   reads (#854).
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('defines attr reaches String.fromEnvironment', () {
    expect(const String.fromEnvironment('E2E_ATTR'), 'from_attr');
  });

  test('extra_dart_defines flag value reaches the test', () {
    expect(const String.fromEnvironment('E2E_FLAG'), 'from_flag');
  });

  test('flag wins over attr on key collision', () {
    expect(const String.fromEnvironment('E2E_WINNER'), 'flag');
  });

  test('FlutterVersion reports the SDK, as under flutter test', () {
    expect(FlutterVersion.version, matches(RegExp(r'^\d+\.\d+\.\d+$')));
    expect(FlutterVersion.channel, 'stable');
    expect(FlutterVersion.gitUrl, 'https://github.com/flutter/flutter.git');
    expect(
      FlutterVersion.frameworkRevision,
      matches(RegExp(r'^[0-9a-f]{10}$')),
    );
    expect(FlutterVersion.engineRevision, matches(RegExp(r'^[0-9a-f]{10}$')));
    expect(FlutterVersion.dartVersion, matches(RegExp(r'^\d+\.\d+\.\d+')));
  });
}
