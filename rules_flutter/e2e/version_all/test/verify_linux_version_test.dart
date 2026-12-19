/// Verifies `version.json` inside built Linux bundles for pubspec, attribute,
/// and flag version sources.
library;

import 'dart:io';

import 'version_check.dart';

void main() {
  final expected = expectedVersions();
  final okPubspec = checkJsonVersion(
    label: 'app_linux (pubspec or flags)',
    path: resolveRunfile(
      '_main/app_linux/app_linux/data/flutter_assets/version.json',
    ),
    expectedVersion: expected.pubspecVersion,
    expectedNumber: expected.pubspecNumber,
  );
  final okAttr = checkJsonVersion(
    label: 'app_linux_override (attrs or flags)',
    path: resolveRunfile(
      '_main/app_linux_override/app_linux_override/data/flutter_assets/'
      'version.json',
    ),
    expectedVersion: expected.attrVersion,
    expectedNumber: expected.attrNumber,
  );
  if (!okPubspec || !okAttr) {
    exit(1);
  }
}
