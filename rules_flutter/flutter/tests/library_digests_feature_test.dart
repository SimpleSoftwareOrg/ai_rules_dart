/// Verifies rules_flutter's `LIBRARY_DIGESTS_FEATURE` matches rules_dart's.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

final RegExp _featureDef = RegExp(
  r'''^LIBRARY_DIGESTS_FEATURE\s*=\s*"([^"]+)"''',
  multiLine: true,
);

String _readConstant(File file) {
  final Match? match = _featureDef.firstMatch(file.readAsStringSync());
  if (match == null) {
    fail('No LIBRARY_DIGESTS_FEATURE string constant in ${file.path}');
  }
  return match.group(1)!;
}

void main() {
  test('matches rules_dart LIBRARY_DIGESTS_FEATURE', () {
    final runfiles = Runfiles.create();
    final String flutterAnchor = Platform.environment['FLUTTER_ANCHOR']!;
    final String dartAnchor = Platform.environment['DART_ANCHOR']!;
    final String flutterFile = runfiles.rlocation(
      flutterAnchor.replaceFirst(
        RegExp(r'/flutter/providers\.bzl$'),
        '/flutter/private/flutter_pub_package_helpers.bzl',
      ),
    );
    final String dartFile = runfiles.rlocation(
      dartAnchor.replaceFirst(
        RegExp(r'/dart/pub/defs\.bzl$'),
        '/dart/private/kernel_library_state.bzl',
      ),
    );
    expect(
      _readConstant(File(flutterFile)),
      equals(_readConstant(File(dartFile))),
    );
  });
}
