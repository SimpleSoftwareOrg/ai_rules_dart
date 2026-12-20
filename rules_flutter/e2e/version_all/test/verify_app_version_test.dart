/// Verifies `FlutterApplicationInfo.version_file` (`version` output group)
/// from pubspec.yaml, attributes, and `--@rules_flutter//flutter:build_*`
/// flags.
library;

import 'dart:io';

import 'version_check.dart';

void main() {
  final expected = expectedVersions();
  final appRel = Platform.environment['APP_VERSION'];
  final attrRel = Platform.environment['ATTR_VERSION'];
  if (appRel == null || attrRel == null) {
    stderr.writeln('FAIL: Missing APP_VERSION / ATTR_VERSION env vars');
    exit(1);
  }
  final okPubspec = checkJsonVersion(
    label: 'app_flutter version output group (pubspec or flags)',
    path: resolveRunfile(appRel),
    expectedVersion: expected.pubspecVersion,
    expectedNumber: expected.pubspecNumber,
    versionKey: 'build_name',
  );
  final okAttr = checkJsonVersion(
    label: 'app_flutter_override version output group (attrs or flags)',
    path: resolveRunfile(attrRel),
    expectedVersion: expected.attrVersion,
    expectedNumber: expected.attrNumber,
    versionKey: 'build_name',
  );
  if (!okPubspec || !okAttr) {
    exit(1);
  }
}
