import 'dart:convert';
import 'dart:io';

/// Verifies the build event file and the execution log of a cold build with
/// `--aspects=@rules_dart//dart:ide.bzl%dart_ide_files` and
/// `--output_groups=dart_ide_packages,dart_ide_generated`.
///
/// The aspect may compile tools (a build_runner's builders, in the exec
/// configuration), but no kernel, analysis or app of the targets themselves.
void main(List<String> args) {
  String? eventsPath;
  String? execLogPath;
  for (final arg in args) {
    if (arg.startsWith('--events=')) {
      eventsPath = arg.substring('--events='.length);
    } else if (arg.startsWith('--exec-log=')) {
      execLogPath = arg.substring('--exec-log='.length);
    }
  }
  if (eventsPath == null ||
      eventsPath.isEmpty ||
      execLogPath == null ||
      execLogPath.isEmpty) {
    stderr.writeln('usage: check_bep.dart --events=<path> --exec-log=<path>');
    exit(64);
  }
  final lines = File(eventsPath).readAsLinesSync();
  final outputGroups = <String>{};
  final files = <String>[];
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
  }

  stdout.writeln('check_bep: targetCompletions=$targetCompletions');
  stdout.writeln('check_bep: outputGroups=$outputGroups');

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
  final List<String> problems = execLogProblems(
    File(execLogPath).readAsStringSync(),
  );
  if (problems.isNotEmpty) {
    stderr.writeln(problems.join('\n'));
    exit(1);
  }
}

/// The problems of the execution log [text] of a cold IDE aspect build: no
/// spawn at all (a cached build proves nothing), no kernel action in the exec
/// configuration (the build_runner's builders compile there, so a rename of
/// the kernel mnemonics would otherwise pass unseen), or a kernel, analysis or
/// app action outside it.
List<String> execLogProblems(String text) {
  final ran = <String, int>{};
  var execKernels = 0;
  final denied = <String>[];
  for (final Map<String, Object?> spawn in _jsonStream(text)) {
    final String mnemonic = spawn['mnemonic'] as String? ?? '';
    ran[mnemonic] = (ran[mnemonic] ?? 0) + 1;
    if (!_kernelOrApp(mnemonic)) continue;
    final outputs = <String>[
      for (final Object? o
          in (spawn['listedOutputs'] as List<Object?>?) ?? const <Object?>[])
        o! as String,
    ];
    if (outputs.every(_inExecConfiguration)) {
      if (mnemonic.startsWith('DartKernel')) execKernels++;
      continue;
    }
    denied.add('$mnemonic of ${spawn['targetLabel']}: ${outputs.first}');
  }
  stdout.writeln('check_bep: spawns=$ran');
  const renamed =
      'Expected the DartKernel actions of the build_runner builders (exec '
      'configuration); none ran, so the mnemonics this check knows may be '
      'out of date.';
  final outside =
      'Unexpected kernel/app action outside the exec configuration:\n'
      '${denied.join('\n')}';
  return <String>[
    if (ran.isEmpty) 'Expected a cold build: the execution log lists no spawn.',
    if (ran.isNotEmpty && execKernels == 0) renamed,
    if (denied.isNotEmpty) outside,
  ];
}

/// The mnemonics of rules_dart's kernel, analysis and app actions:
/// `DartKernel`, `DartKernelBig`, `DartKernelLink`, `DartAnalyze`,
/// `DartAnalyzeBig`, `DartAnalyzerSummary`, `DartCompile`, `DartCompileWeb`,
/// `DartJitSnapshot`, `DartBinaryBundle`, `DartTestRunnerSnapshot`.
bool _kernelOrApp(String mnemonic) =>
    mnemonic.startsWith('DartKernel') ||
    mnemonic.startsWith('DartAnalyz') ||
    mnemonic.startsWith('DartCompile') ||
    mnemonic == 'DartJitSnapshot' ||
    mnemonic == 'DartBinaryBundle' ||
    mnemonic == 'DartTestRunnerSnapshot';

/// Whether [path] is under an exec configuration's output directory, such as
/// `bazel-out/k8-opt-exec/bin/...` or `bazel-out/k8-opt-exec-ST-1234/bin/...`.
bool _inExecConfiguration(String path) {
  final List<String> parts = path.split('/');
  return parts.length > 1 &&
      parts[0] == 'bazel-out' &&
      RegExp(r'-exec(-ST-[0-9a-f]+)?$').hasMatch(parts[1]);
}

/// The objects of the stream of pretty-printed JSON objects Bazel writes for
/// `--execution_log_json_file`.
Iterable<Map<String, Object?>> _jsonStream(String text) sync* {
  var depth = 0;
  var start = 0;
  var inString = false;
  var escaped = false;
  for (var i = 0; i < text.length; i++) {
    final String c = text[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (c == r'\') {
        escaped = true;
      } else if (c == '"') {
        inString = false;
      }
    } else if (c == '"') {
      inString = true;
    } else if (c == '{') {
      if (depth == 0) start = i;
      depth++;
    } else if (c == '}' && --depth == 0) {
      yield jsonDecode(text.substring(start, i + 1)) as Map<String, Object?>;
    }
  }
}
