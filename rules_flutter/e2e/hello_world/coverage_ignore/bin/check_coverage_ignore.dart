import 'dart:io';

void main(List<String> args) {
  final String? workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  final String root = workspace ?? '.';
  var mode = 'ignore';
  String? explicitReport;
  for (final arg in args) {
    if (arg.startsWith('--mode=')) {
      mode = arg.substring('--mode='.length);
    } else {
      explicitReport = arg;
    }
  }
  final String reportPath =
      explicitReport ?? '$root/bazel-out/_coverage/_coverage_report.dat';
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
  final RegExp badSf = RegExp(
    r'^(package:|org-dartlang-app:|external/|.*/flutter/packages/)',
  );
  final nonEmptyRecords = <String>{};
  for (final MapEntry<String, List<String>> entry in records.entries) {
    final String sf = entry.key;
    final List<String> lines = entry.value;
    if (badSf.hasMatch(sf)) {
      failures.add('unexpected non-workspace SF: $sf');
    } else if (!File('$root/$sf').existsSync()) {
      failures.add('SF path does not exist in workspace $root: $sf');
    }
    if (sf.contains('ignored_file.dart')) {
      final bool hasData = lines.any(
        (String l) =>
            l.startsWith('DA:') ||
            l.startsWith('FN:') ||
            l.startsWith('FNDA:') ||
            l.startsWith('BRDA:'),
      );
      if (hasData || !lines.contains('LF:0') || !lines.contains('LH:0')) {
        failures.add(
          'expected ignored_file.dart to be ignored (empty baseline only), got $lines',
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
        executed: const [18],
        unexecuted: const [8],
        absent: const [11, 14, 15, 22],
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
    default:
      failures.add('unknown --mode=$mode');
  }

  if (failures.isNotEmpty) {
    for (final String failure in failures) {
      stderr.writeln('FAIL: $failure');
    }
    exit(1);
  }
  stdout.writeln('OK: coverage check ($mode) passed');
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
