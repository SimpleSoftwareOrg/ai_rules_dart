/// Verifies `Info.plist` inside built iOS `.ipa` bundles for pubspec,
/// attribute, and flag version sources.
library;

import 'dart:io';

import 'version_check.dart';

void main() {
  final expected = expectedVersions();
  final okPubspec = checkAppleArchiveVersion(
    label: 'app_ios (pubspec or flags)',
    archivePath: resolveRunfile('_main/app_ios.ipa'),
    plistRelativePath: 'Payload/app_ios.app/Info.plist',
    expectedVersion: expected.pubspecVersion,
    expectedNumber: expected.pubspecNumber,
  );
  final okAttr = checkAppleArchiveVersion(
    label: 'app_ios_override (attrs or flags)',
    archivePath: resolveRunfile('_main/app_ios_override.ipa'),
    plistRelativePath: 'Payload/app_ios_override.app/Info.plist',
    expectedVersion: expected.attrVersion,
    expectedNumber: expected.attrNumber,
  );
  if (!okPubspec || !okAttr) {
    exit(1);
  }
}
