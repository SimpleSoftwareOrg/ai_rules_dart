/// The Dart plugin registrant of the app names `git_beta` (`GitBetaDart`).
library;

import 'dart:io';

const _plugin = 'git_beta';
const _dartPluginClass = 'GitBetaDart';
const _dartRegistrant = 'app_dart_registrant.dart';

String _read(String relativePath) {
  final srcDir = Platform.environment['TEST_SRCDIR'];
  final workspace = Platform.environment['TEST_WORKSPACE'];
  if (srcDir == null || workspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }
  final file = File('$srcDir/$workspace/$relativePath');
  if (!file.existsSync()) {
    stderr.writeln('$relativePath was not generated (looked at ${file.path})');
    exit(1);
  }
  return file.readAsStringSync();
}

void main() {
  final dart = _read(_dartRegistrant);
  final hasCall = RegExp(
    '\\b$_dartPluginClass\\.registerWith\\(\\)',
  ).hasMatch(dart);
  final hasImport = dart.contains("import 'package:$_plugin/$_plugin.dart'");
  if (!hasCall || !hasImport) {
    stderr
      ..writeln('FAIL: $_dartRegistrant does not register $_plugin')
      ..writeln(dart);
    exit(1);
  }
}
