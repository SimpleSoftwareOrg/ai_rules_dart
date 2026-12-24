import 'dart:io';

void main(List<String> args) {
  final workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  final root = workspace ?? '.';
  var mode = 'ignore';
  String? explicitReport;
  for (final arg in args) {
    if (arg.startsWith('--mode=')) {
      mode = arg.substring('--mode='.length);
    } else if (arg.startsWith('-')) {
      stderr.writeln('FAIL: unknown option: $arg');
      exit(1);
    } else if (explicitReport == null) {
      explicitReport = arg;
    } else {
      stderr.writeln('FAIL: unexpected extra argument: $arg');
      exit(1);
    }
  }
  final defaultRelPath =
      (mode == 'scope-default' || mode == 'scope-instrumented')
      ? 'bazel-testlogs/hello_coverage_scope_test/coverage.dat'
      : 'bazel-out/_coverage/_coverage_report.dat';
  final reportPath = explicitReport == null
      ? _joinWorkspacePath(root, defaultRelPath)
      : (File(explicitReport).isAbsolute
            ? explicitReport
            : _joinWorkspacePath(root, explicitReport));
  final reportFile = File(reportPath);
  if (!reportFile.existsSync()) {
    stderr.writeln('FAIL: missing coverage report at $reportPath');
    exit(1);
  }
  final report = reportFile.readAsStringSync();
  if (mode != 'scope-default' && report.trim().isEmpty) {
    stderr.writeln('FAIL: empty coverage report at $reportPath');
    exit(1);
  }

  final records = <String, List<String>>{};
  var endOfRecordCount = 0;
  String? currentSf;
  for (final rawLine in report.split('\n')) {
    final line = rawLine.trimRight();
    if (line.startsWith('SF:')) {
      currentSf = line.substring(3);
      records.putIfAbsent(currentSf, () => <String>[]);
    } else if (line == 'end_of_record') {
      endOfRecordCount++;
      currentSf = null;
    } else if (currentSf != null && line.isNotEmpty) {
      records[currentSf]!.add(line);
    }
  }

  final failures = <String>[];
  final badSf = RegExp(
    '^(package:|org-dartlang-app:|external/|.*/flutter/packages/)',
  );
  final helloTestSf = RegExp(r'(?:^|/)hello_test\.dart$');
  final nonEmptyRecords = <String>{};
  for (final entry in records.entries) {
    final sf = entry.key;
    final normalizedSf = sf.replaceAll(r'\', '/');
    final lines = entry.value;
    if (badSf.hasMatch(normalizedSf)) {
      failures.add('unexpected non-workspace SF: $sf');
    } else if (!File(_joinWorkspacePath(root, sf)).existsSync()) {
      failures.add('SF path does not exist in workspace $root: $sf');
    }
    if (sf.contains('ignored_file.dart')) {
      final hasData = lines.any(
        (l) =>
            l.startsWith('DA:') ||
            l.startsWith('FN:') ||
            l.startsWith('FNDA:') ||
            l.startsWith('BRDA:'),
      );
      if (hasData || !lines.contains('LF:0') || !lines.contains('LH:0')) {
        failures.add(
          'expected ignored_file.dart to be ignored (empty baseline only), '
          'got $lines',
        );
      }
      continue;
    }
    if (sf.contains('ignored_generated.freezed.dart')) {
      failures.add(
        'expected ignored_generated.freezed.dart to be omitted, found SF:$sf',
      );
    }
    if (sf.endsWith('.g.dart')) {
      failures.add('expected .g.dart to be absent by default, found SF:$sf');
    }
    nonEmptyRecords.add(sf);
  }

  switch (mode) {
    case 'ignore':
      if (!records.containsKey('hello_test.dart')) {
        failures.add('expected SF:hello_test.dart, got ${records.keys}');
      }
      _checkDa(
        records,
        'coverage_ignore/lib/cov_logic.dart',
        executed: const [19],
        unexecuted: const [9],
        absent: const [12, 15, 16, 23],
        failures: failures,
      );
      _checkDa(
        records,
        'coverage_ignore/test/cov_ignore_test.dart',
        executed: const [8],
        unexecuted: const [],
        absent: const [13],
        failures: failures,
      );
    case 'changed-comment':
      _checkDa(
        records,
        'coverage_ignore/lib/cov_logic.dart',
        executed: const [19],
        unexecuted: const [],
        absent: const [9, 12, 15, 16, 23],
        failures: failures,
      );
    case 'combined':
      const expected = <String>{
        'coverage_ignore/lib/cov_logic.dart',
        'mixed_dart/lib/mixed_dart.dart',
        'mixed_flutter/lib/mixed_flutter.dart',
        'mixed_pure/lib/pure.dart',
      };
      _checkExactKeys(nonEmptyRecords, expected, failures);
    case 'filtered':
      const expected = <String>{'mixed_flutter/lib/mixed_flutter.dart'};
      _checkExactKeys(nonEmptyRecords, expected, failures);
    case 'scope-default':
      for (final sf in records.keys) {
        final normalizedSf = sf.replaceAll(r'\', '/');
        if (helloTestSf.hasMatch(normalizedSf)) {
          failures.add(
            'default --instrument_test_targets=false unexpectedly '
            'instrumented $sf',
          );
        }
      }
    case 'scope-instrumented':
      if (!records.containsKey('hello_test.dart')) {
        failures.add(
          'report does not emit exact workspace path SF:hello_test.dart '
          '(got ${records.keys.toList()})',
        );
      }
      if (!File(_joinWorkspacePath(root, 'hello_test.dart')).existsSync()) {
        failures.add(
          'expected workspace file hello_test.dart does not exist in $root',
        );
      }
      if (endOfRecordCount < 1) {
        failures.add('report holds no end_of_record');
      }
    default:
      failures.add('unknown --mode=$mode');
  }

  if (failures.isNotEmpty) {
    for (final failure in failures) {
      stderr.writeln('FAIL: $failure');
    }
    exit(1);
  }
  stdout.writeln('OK: coverage check ($mode) passed');
}

String _joinWorkspacePath(String root, String relativePath) {
  final trimmedRoot = (root.endsWith('/') || root.endsWith(r'\'))
      ? root.substring(0, root.length - 1)
      : root;
  final nativeRel = relativePath
      .replaceAll('/', Platform.pathSeparator)
      .replaceAll(r'\', Platform.pathSeparator);
  return '$trimmedRoot${Platform.pathSeparator}$nativeRel';
}

void _checkExactKeys(
  Set<String> actual,
  Set<String> expected,
  List<String> failures,
) {
  for (final want in expected) {
    if (!actual.contains(want)) {
      failures.add('missing SF:$want (saw ${actual.toList()..sort()})');
    }
  }
  for (final got in actual) {
    if (!expected.contains(got)) {
      failures.add(
        'unexpected SF:$got (expected ${expected.toList()..sort()})',
      );
    }
  }
}

void _checkDa(
  Map<String, List<String>> records,
  String sf, {
  required List<int> executed,
  required List<int> unexecuted,
  required List<int> absent,
  required List<String> failures,
}) {
  final lines = records[sf];
  if (lines == null) {
    failures.add('missing SF:$sf (saw ${records.keys.join(', ')})');
    return;
  }
  final hits = <int, int>{};
  for (final line in lines) {
    if (!line.startsWith('DA:')) continue;
    final parts = line.substring(3).split(',');
    if (parts.length < 2) continue;
    final lineNo = int.tryParse(parts[0]);
    final count = int.tryParse(parts[1]);
    if (lineNo != null && count != null) {
      hits[lineNo] = count;
    }
  }
  for (final lineNo in executed) {
    final count = hits[lineNo];
    if (count == null || count <= 0) {
      final got = count == null ? 'none' : 'DA:$lineNo,$count';
      failures.add('$sf: expected executed DA:$lineNo,<n> (n > 0), got $got');
    }
  }
  for (final lineNo in unexecuted) {
    if (hits[lineNo] != 0) {
      final got = hits[lineNo] == null ? 'none' : 'DA:$lineNo,${hits[lineNo]}';
      failures.add('$sf: expected unexecuted DA:$lineNo,0, got $got');
    }
  }
  for (final lineNo in absent) {
    if (hits.containsKey(lineNo)) {
      failures.add(
        '$sf: expected DA:$lineNo to be excluded, found '
        'DA:$lineNo,${hits[lineNo]}',
      );
    }
  }
}
