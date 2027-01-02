/// Runs a set of tests under two settings and prints every test whose result,
/// count or output differs.
///
/// ```
/// cd rules_dart/tools
/// bazel run //perf:compare_tests -- --workspace=DIR \
///   --a="" --b="--@rules_dart//dart:SOME_FLAG=VALUE" //:parity
/// ```
///
/// `--bazel=CMD` (words split on spaces), `--traces` compares stack frames
/// too. Exit 0: no difference. 1: differences. 2: nothing could be compared.
library;

import 'dart:io';

import 'package:perf/src/compare_tests.dart';

Future<Map<String, TargetResult>> _run(
  List<String> bazel,
  String workspace,
  List<String> flags,
  List<String> targets, {
  required bool traces,
}) async {
  final tmp = Directory.systemTemp.createTempSync('compare_tests');
  try {
    final events = '${tmp.path}/events.json';
    final argv = [
      ...bazel,
      'test',
      ...flags,
      '--cache_test_results=no',
      '--keep_going',
      '--build_event_json_file=$events',
      ...targets,
    ];
    stdout.writeln(argv.join(' '));
    final p = await Process.start(
      argv.first,
      argv.sublist(1),
      workingDirectory: workspace,
      mode: ProcessStartMode.inheritStdio,
    );
    final code = await p.exitCode;
    // 0: passed, 1: something did not build, 3: a test failed.
    if (code != 0 && code != 1 && code != 3) {
      throw StateError('bazel exited $code');
    }
    return readBuildEvents(
      File(events).readAsLinesSync(),
      (uri) => File.fromUri(uri).readAsStringSync(),
      traces: traces,
    );
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

Future<void> main(List<String> args) async {
  final options = <String, String>{};
  final targets = <String>[];
  for (final arg in args) {
    final eq = arg.indexOf('=');
    if (!arg.startsWith('--')) {
      targets.add(arg);
    } else {
      options[arg.substring(2, eq < 0 ? arg.length : eq)] = eq < 0
          ? ''
          : arg.substring(eq + 1);
    }
  }
  final unknown = options.keys.toSet().difference({
    'workspace',
    'a',
    'b',
    'bazel',
    'traces',
  });
  if (unknown.isNotEmpty ||
      targets.isEmpty ||
      !options.containsKey('workspace') ||
      !options.containsKey('a') ||
      !options.containsKey('b')) {
    stderr.writeln(
      'usage: compare_tests --workspace=DIR --a=FLAGS --b=FLAGS '
      '[--bazel=CMD] [--traces] TARGET...',
    );
    exit(2);
  }
  List<String> words(String s) =>
      s.split(' ').where((w) => w.isNotEmpty).toList();
  final results = <Map<String, TargetResult>>[];
  for (final side in ['a', 'b']) {
    results.add(
      await _run(
        words(options['bazel'] ?? 'bazel'),
        options['workspace']!,
        words(options[side]!),
        targets,
        traces: options.containsKey('traces'),
      ),
    );
  }
  final [a, b] = results;
  final tests = a.values.fold<int>(0, (n, t) => n + t.cases.length);
  final found = differences(a, b);
  found.forEach(stdout.writeln);
  stdout.writeln(
    '${a.length} targets, $tests tests under a: ${found.length} differences',
  );
  if (tests == 0) {
    stderr.writeln('no test ran under a: nothing was compared');
    exit(2);
  }
  exit(found.isEmpty ? 0 : 1);
}
