import 'dart:io';

void main(List<String> args) {
  final String? workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  final String reportPath = args.isNotEmpty
      ? args.first
      : '${workspace ?? '.'}/bazel-out/_coverage/_coverage_report.dat';
  final reportFile = File(reportPath);
  if (!reportFile.existsSync()) {
    stderr.writeln('FAIL: missing coverage report at $reportPath');
    exit(1);
  }
  final String report = reportFile.readAsStringSync();
  if (report.trim().isEmpty) {
    stderr.writeln('FAIL: empty coverage report at $reportPath');
    exit(1);
  }

  final records = <String, List<String>>{};
  String? currentSf;
  for (final String rawLine in report.split('\n')) {
    final String line = rawLine.trimRight();
    if (line.startsWith('SF:')) {
      currentSf = line.substring(3);
      records.putIfAbsent(currentSf, () => <String>[]);
    } else if (line == 'end_of_record') {
      currentSf = null;
    } else if (currentSf != null && line.isNotEmpty) {
      records[currentSf]!.add(line);
    }
  }

  final failures = <String>[];

  final bool hasHello = records.keys.any(
    (sf) => sf.endsWith('hello_test.dart'),
  );
  if (!hasHello) {
    failures.add('expected SF ending in hello_test.dart, got ${records.keys}');
  }

  final RegExp frameworkSf = RegExp(
    r'^(package:(flutter|flutter_test|sky_engine|test_api)/|.*/flutter/packages/)',
  );
  for (final String sf in records.keys) {
    if (frameworkSf.hasMatch(sf)) {
      failures.add('unexpected Flutter framework SF: $sf');
    }
    if (sf.contains('ignored_file.dart')) {
      failures.add('expected ignored_file.dart to be omitted, found SF:$sf');
    }
    if (sf.contains('ignored_generated.freezed.dart')) {
      failures.add(
        'expected ignored_generated.freezed.dart to be omitted, found SF:$sf',
      );
    }
  }

  _checkDa(
    records,
    'package:coverage_ignore/cov_logic.dart',
    executed: const [18],
    unexecuted: const [8],
    absent: const [11, 14, 15, 22],
    failures: failures,
  );

  _checkDa(
    records,
    'org-dartlang-app:///coverage_ignore/test/cov_ignore_test.dart',
    executed: const [8],
    unexecuted: const [],
    absent: const [13],
    failures: failures,
  );

  if (failures.isNotEmpty) {
    for (final String failure in failures) {
      stderr.writeln('FAIL: $failure');
    }
    exit(1);
  }
  stdout.writeln('OK: coverage ignore directives honoured in combined LCOV');
}

void _checkDa(
  Map<String, List<String>> records,
  String sf, {
  required List<int> executed,
  required List<int> unexecuted,
  required List<int> absent,
  required List<String> failures,
}) {
  final List<String>? lines = records[sf];
  if (lines == null) {
    failures.add('missing SF:$sf (saw ${records.keys.join(', ')})');
    return;
  }
  final hits = <int, int>{};
  for (final String line in lines) {
    if (!line.startsWith('DA:')) continue;
    final List<String> parts = line.substring(3).split(',');
    if (parts.length < 2) continue;
    final int? lineNo = int.tryParse(parts[0]);
    final int? count = int.tryParse(parts[1]);
    if (lineNo != null && count != null) {
      hits[lineNo] = count;
    }
  }
  for (final int lineNo in executed) {
    final int? count = hits[lineNo];
    if (count == null || count <= 0) {
      failures.add(
        '$sf: expected executed DA:$lineNo,<n> (n > 0), got ${count == null ? 'none' : 'DA:$lineNo,$count'}',
      );
    }
  }
  for (final int lineNo in unexecuted) {
    if (hits[lineNo] != 0) {
      failures.add(
        '$sf: expected unexecuted DA:$lineNo,0, got ${hits[lineNo] == null ? 'none' : 'DA:$lineNo,${hits[lineNo]}'}',
      );
    }
  }
  for (final int lineNo in absent) {
    if (hits.containsKey(lineNo)) {
      failures.add(
        '$sf: expected DA:$lineNo to be excluded, found DA:$lineNo,${hits[lineNo]}',
      );
    }
  }
}
