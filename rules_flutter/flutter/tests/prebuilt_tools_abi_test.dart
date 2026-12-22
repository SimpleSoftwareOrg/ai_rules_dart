/// Checks that rules_flutter's literal prebuilt tool ABIs match rules_dart's.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

final RegExp _abiTable = RegExp(
  r'PREBUILT_TOOL_ABI\s*=\s*\{([^}]*)\}',
  dotAll: true,
);
final RegExp _analyzerSummaryEntry = RegExp(
  r'''["']analyzer_summary["']\s*:\s*(\d+)''',
);
final RegExp _flutterLiteralAbi = RegExp(
  r'''entry\[["']abi["']\]\s*=\s*(\d+)''',
);

final RegExp _moduleCompilerAbi = RegExp(
  r'^MODULE_COMPILER_ABI\s*=\s*(\d+)',
  multiLine: true,
);
final RegExp _flutterLiteralModuleCompilerAbi = RegExp(
  r'''["']module_compiler_abi["']\s*:\s*(\d+)''',
);

int _analyzerSummaryAbi(String source) {
  final List<RegExpMatch> tables = _abiTable.allMatches(source).toList();
  expect(tables, hasLength(1), reason: 'expected one PREBUILT_TOOL_ABI table');
  final List<RegExpMatch> entries = _analyzerSummaryEntry
      .allMatches(tables.single.group(1)!)
      .toList();
  expect(
    entries,
    hasLength(1),
    reason: 'expected one analyzer_summary entry in PREBUILT_TOOL_ABI',
  );
  return int.parse(entries.single.group(1)!);
}

void main() {
  final runfiles = Runfiles.create();
  final String flutterRoot = runfiles
      .rlocation(Platform.environment['FLUTTER_ANCHOR']!)
      .replaceFirst(RegExp(r'/flutter/providers\.bzl$'), '');
  final String dartRoot = runfiles
      .rlocation(Platform.environment['DART_ANCHOR']!)
      .replaceFirst(RegExp(r'/dart/pub/defs\.bzl$'), '');

  test('rules_flutter prebuilt tool ABI literals equal rules_dart', () {
    final int expected = _analyzerSummaryAbi(
      File('$dartRoot/dart/private/prebuilt_tools.bzl').readAsStringSync(),
    );
    final String flutterSource = File(
      '$flutterRoot/flutter/private/prebuilt_tools.bzl',
    ).readAsStringSync();
    final List<int> literals = [
      for (final RegExpMatch match in _flutterLiteralAbi.allMatches(
        flutterSource,
      ))
        int.parse(match.group(1)!),
    ];
    expect(
      literals,
      isNotEmpty,
      reason: 'expected literal entry["abi"] assignments in prebuilt_tools.bzl',
    );
    expect(
      literals,
      everyElement(expected),
      reason:
          'rules_flutter prebuilt tool ABI $literals must equal rules_dart '
          'PREBUILT_TOOL_ABI["analyzer_summary"] == $expected',
    );
  });

  test('rules_flutter module compiler ABI literal equals rules_dart', () {
    final List<RegExpMatch> expected = _moduleCompilerAbi
        .allMatches(
          File(
            '$dartRoot/dart/private/prebuilt_tools.bzl',
          ).readAsStringSync(),
        )
        .toList();
    expect(expected, hasLength(1), reason: 'expected one MODULE_COMPILER_ABI');
    final List<RegExpMatch> literals = _flutterLiteralModuleCompilerAbi
        .allMatches(
          File(
            '$flutterRoot/flutter/private/prebuilt_tools.bzl',
          ).readAsStringSync(),
        )
        .toList();
    expect(literals, hasLength(1), reason: 'expected one module_compiler_abi');
    expect(literals.single.group(1), expected.single.group(1));
  });
}
