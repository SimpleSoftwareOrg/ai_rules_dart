/// Verifies `Contents/Info.plist` inside built macOS `.zip` bundles for
/// pubspec, attribute, and flag version sources.
library;

import 'dart:io';

import 'version_check.dart';

void main() {
  final expected = expectedVersions();
  final okPubspec = checkAppleArchiveVersion(
    label: 'app_macos (pubspec or flags)',
    archivePath: resolveRunfile('_main/app_macos.zip'),
    plistRelativePath: 'app_macos.app/Contents/Info.plist',
    expectedVersion: expected.pubspecVersion,
    expectedNumber: expected.pubspecNumber,
    useDitto: true,
  );
  final okAttr = checkAppleArchiveVersion(
    label: 'app_macos_override (attrs or flags)',
    archivePath: resolveRunfile('_main/app_macos_override.zip'),
    plistRelativePath: 'app_macos_override.app/Contents/Info.plist',
    expectedVersion: expected.attrVersion,
    expectedNumber: expected.attrNumber,
    useDitto: true,
  );
  if (!okPubspec || !okAttr) {
    exit(1);
  }
}
