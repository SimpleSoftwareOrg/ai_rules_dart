import 'dart:convert';
import 'dart:io';

/// Verifies a Bazel build event JSON file emitted with
/// `--aspects=@rules_dart//dart:ide.bzl%dart_ide_files` and
/// `--output_groups=dart_ide_packages,dart_ide_generated`.
void main(List<String> args) {
  String? eventsPath;
  for (final arg in args) {
    if (arg.startsWith('--events=')) {
      eventsPath = arg.substring('--events='.length);
    }
  }
  if (eventsPath == null || eventsPath.isEmpty) {
    stderr.writeln('usage: check_bep.dart --events=<path>');
    exit(64);
  }
  final lines = File(eventsPath).readAsLinesSync();
  final outputGroups = <String>{};
  final files = <String>[];
  final mnemonics = <String, int>{};
  var targetCompletions = 0;

  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    final event = jsonDecode(line) as Map<String, Object?>;
    final id =
        (event['id'] as Map<String, Object?>?) ?? const <String, Object?>{};
    final completed = event['completed'] as Map<String, Object?>?;
    if (completed != null && id['targetCompleted'] != null) {
      targetCompletions++;
      if (completed['success'] != true) {
        stderr.writeln('Target failed in IDE build: ${id['targetCompleted']}');
        exit(1);
      }
      for (final Object? rawGroup
          in (completed['outputGroup'] as List<Object?>?) ??
              const <Object?>[]) {
        final group = rawGroup! as Map<String, Object?>;
        outputGroups.add(group['name']! as String);
      }
    }
    final namedSet = event['namedSetOfFiles'] as Map<String, Object?>?;
    if (namedSet != null) {
      for (final Object? rawFile
          in (namedSet['files'] as List<Object?>?) ?? const <Object?>[]) {
        final file = rawFile! as Map<String, Object?>;
        files.add(file['name']! as String);
      }
    }
    final metrics = event['buildMetrics'] as Map<String, Object?>?;
    final actionSummary = metrics?['actionSummary'] as Map<String, Object?>?;
    for (final Object? rawData
        in (actionSummary?['actionData'] as List<Object?>?) ??
            const <Object?>[]) {
      final data = rawData! as Map<String, Object?>;
      final mnemonic = data['mnemonic']! as String;
      final rawCount = data['actionsExecuted'];
      final count = rawCount is int ? rawCount : int.tryParse('$rawCount') ?? 0;
      if (count > 0) {
        mnemonics[mnemonic] = (mnemonics[mnemonic] ?? 0) + count;
      }
    }
  }

  stdout.writeln('check_bep: targetCompletions=$targetCompletions');
  stdout.writeln('check_bep: outputGroups=$outputGroups');
  stdout.writeln('check_bep: actionMnemonics=$mnemonics');

  if (targetCompletions == 0) {
    stderr.writeln('Expected at least one targetCompleted event.');
    exit(1);
  }
  const allowedGroups = <String>{'dart_ide_packages', 'dart_ide_generated'};
  final unexpectedGroups = outputGroups.difference(allowedGroups);
  if (unexpectedGroups.isNotEmpty) {
    stderr.writeln('Unexpected output groups built: $unexpectedGroups');
    exit(1);
  }
  for (final name in files) {
    if (name.endsWith('.dill') ||
        name.endsWith('.aot') ||
        name.endsWith('.exe') ||
        name.endsWith('.jit') ||
        name.endsWith('.analyzed')) {
      stderr.writeln('Unexpected compiled/kernel output in BEP: $name');
      exit(1);
    }
  }
  for (final mnemonic in mnemonics.keys) {
    if (mnemonic == 'DartAnalyze' ||
        mnemonic == 'DartTestRunner' ||
        mnemonic == 'DartCompile' ||
        mnemonic == 'DartBinary' ||
        mnemonic == 'DartExe' ||
        mnemonic == 'DartAot' ||
        mnemonic == 'DartJit' ||
        mnemonic == 'DartKernel') {
      stderr.writeln('Unexpected kernel/app action executed: $mnemonic');
      exit(1);
    }
  }
}
