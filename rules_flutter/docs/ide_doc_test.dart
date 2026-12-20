/// Verifies the Flutter IDE guide launch and run configuration examples match
/// `flutter_dev ide` output and checks required guide sections.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/ide.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

String _requireEnv(String key) {
  final String? value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    fail('$key must be set by //docs:ide_doc_test');
  }
  return value;
}

String _extractBlock(String markdown, String blockName) {
  final marker = '<!-- block: $blockName -->';
  final List<String> lines = markdown.split('\n');
  final int markerIndex = lines.indexWhere((String l) => l.trim() == marker);
  if (markerIndex < 0) {
    fail('missing block marker `$marker`');
  }
  var start = -1;
  for (int i = markerIndex + 1; i < lines.length; i++) {
    final String trimmed = lines[i].trimLeft();
    if (trimmed.isEmpty) continue;
    if (trimmed.startsWith('```')) {
      start = i + 1;
      break;
    }
    fail('expected code fence after `$marker`, got: ${lines[i]}');
  }
  if (start < 0) {
    fail('unclosed block after `$marker`');
  }
  final int indent =
      lines[start - 1].length - lines[start - 1].trimLeft().length;
  final buf = StringBuffer();
  for (var i = start; i < lines.length; i++) {
    final String line = lines[i];
    if (line.trimLeft().startsWith('```')) {
      return buf.toString();
    }
    buf.writeln(line.length >= indent ? line.substring(indent) : line);
  }
  fail('unterminated code fence for `$marker`');
}

void main() {
  final runfiles = Runfiles.create();
  final String ideDoc = File(
    runfiles.rlocation(_requireEnv('IDE_DOC_RLOCATION')),
  ).readAsStringSync();

  test('VS Code launch example matches flutter_dev ide output', () {
    final String block = _extractBlock(ideDoc, 'flutter-dev-vscode-launch');
    final String json = const JsonEncoder.withIndent('  ').convert(
      vscodeLaunch(const <IdeLaunchTarget>[
        IdeLaunchTarget(
          target: '//:app',
          program: 'lib/main.dart',
          flags: <String>['--bazel-target=//:app'],
        ),
      ]),
    );
    expect(block, equals('$json\n'));
  });

  test('VS Code settings example matches flutter_dev ide output', () {
    final String block = _extractBlock(ideDoc, 'flutter-dev-vscode-settings');
    final String json = const JsonEncoder.withIndent('  ').convert(
      vscodeRecommendedSettings('<flutter-sdk-root>'),
    );
    expect(block, equals('$json\n'));
  });

  test('IntelliJ run config example matches flutter_dev ide output', () {
    final String block = _extractBlock(ideDoc, 'flutter-dev-intellij-run');
    final String expected = intellijRunConfiguration(
      target: '//:app',
      program: 'lib/main.dart',
    );
    expect(block, equals(expected));
  });

  test('IDE guide covers all required sections', () {
    for (final requiredSection in <String>[
      '| Completion |',
      '| Generated files |',
      '| Breakpoints |',
      '| Reload on save |',
      '| DevTools |',
      '| Run a test |',
      '| Debug a test |',
      '## Neovim',
      '## Zed',
      '## Xcode',
      '## Generated code in the dev loop',
      '## The editor shows red lines',
      '"bazel-*/**"',
      'BazelBuild.vscode-bazel',
    ]) {
      expect(ideDoc, contains(requiredSection));
    }
  });
}
