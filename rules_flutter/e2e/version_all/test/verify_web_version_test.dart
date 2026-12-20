/// Verifies `version.json` inside built Web bundles for pubspec, attribute, and
/// flag version sources.
library;

import 'dart:io';

import 'version_check.dart';

void main() {
  final expected = expectedVersions();
  final okPubspec = checkJsonVersion(
    label: 'app_web (pubspec or flags)',
    path: resolveRunfile('_main/app_web_web/version.json'),
    expectedVersion: expected.pubspecVersion,
    expectedNumber: expected.pubspecNumber,
  );
  final okAttr = checkJsonVersion(
    label: 'app_web_override (attrs or flags)',
    path: resolveRunfile('_main/app_web_override_web/version.json'),
    expectedVersion: expected.attrVersion,
    expectedNumber: expected.attrNumber,
  );
  if (!okPubspec || !okAttr) {
    exit(1);
  }
}
