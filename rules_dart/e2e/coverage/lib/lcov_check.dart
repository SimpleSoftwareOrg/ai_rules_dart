/// Checks one source file's records in a combined LCOV report.
///
/// "Collected nothing, reported 100%" is the failure this exists to catch, so
/// every expectation demands a record: an absent one is a failure, never a
/// skip. [checkLcov] returns one message per failed assertion, each naming the
/// assertion and what it expected; an empty list means the report passed.
library;

/// What a report must say about one source file.
class LcovExpectation {
  LcovExpectation({
    required this.file,
    required this.executed,
    required this.unexecuted,
    required this.uncalled,
    this.absentLines = const <int>[],
    this.absentFunctions = const <String>[],
    this.absentFiles = const <String>[],
    this.ignoredFiles = const <String>[],
  });

  /// Parses `--file=`, `--executed=`, `--unexecuted=`, `--uncalled=`,
  /// `--absent-line=`, `--absent-function=`, `--absent-file=`, and
  /// `--ignored-file=` arguments. Throws [FormatException] on anything else or
  /// when no file is named.
  factory LcovExpectation.parse(Iterable<String> args) {
    String? file;
    final List<int> executed = <int>[];
    final List<int> unexecuted = <int>[];
    final List<String> uncalled = <String>[];
    final List<int> absentLines = <int>[];
    final List<String> absentFunctions = <String>[];
    final List<String> absentFiles = <String>[];
    final List<String> ignoredFiles = <String>[];
    for (final String arg in args) {
      final int eq = arg.indexOf('=');
      final String key = eq < 0 ? arg : arg.substring(0, eq);
      final String value = eq < 0 ? '' : arg.substring(eq + 1);
      switch (key) {
        case '--file':
          file = value;
        case '--executed':
          executed.add(int.parse(value));
        case '--unexecuted':
          unexecuted.add(int.parse(value));
        case '--uncalled':
          uncalled.add(value);
        case '--absent-line':
          absentLines.add(int.parse(value));
        case '--absent-function':
          absentFunctions.add(value);
        case '--absent-file':
          absentFiles.add(value);
        case '--ignored-file':
          ignoredFiles.add(value);
        default:
          throw FormatException('unknown argument `$arg`');
      }
    }
    if (file == null || file.isEmpty) {
      throw const FormatException(
        '--file=<workspace-relative path> is required',
      );
    }
    return LcovExpectation(
      file: file,
      executed: executed,
      unexecuted: unexecuted,
      uncalled: uncalled,
      absentLines: absentLines,
      absentFunctions: absentFunctions,
      absentFiles: absentFiles,
      ignoredFiles: ignoredFiles,
    );
  }

  /// The workspace-relative path the report's `SF:` record must carry.
  final String file;

  /// Lines that must appear as `DA:<line>,<n>` with `n > 0`.
  final List<int> executed;

  /// Lines that must appear as `DA:<line>,0`.
  final List<int> unexecuted;

  /// Functions that must appear as `FNDA:0,<name>`.
  final List<String> uncalled;

  /// Lines that must not appear in `DA:` or `BRDA:` records.
  final List<int> absentLines;

  /// Functions that must not appear in `FN:` or `FNDA:` records.
  final List<String> absentFunctions;

  /// Paths or suffixes that must not appear in any `SF:` record.
  final List<String> absentFiles;

  /// Paths or suffixes that must either have no `SF:` record or only an empty
  /// Bazel baseline record (`LF:0`, `LH:0`, `FNF:0`, `FNH:0`, no `DA:`/`FN:`/`BRDA:`).
  final List<String> ignoredFiles;
}

/// The failed assertions of [report] against [expect]; empty when it passes.
List<String> checkLcov(String report, LcovExpectation expect) {
  final List<String> failures = <String>[];
  for (final String absent in expect.absentFiles) {
    for (final String raw in report.split('\n')) {
      final String line = raw.trimRight();
      if (!line.startsWith('SF:')) continue;
      final String path = line.substring(3);
      if (path == absent || path.endsWith('/$absent')) {
        failures.add(
          'absent file: expected no `SF:` matching $absent, found `SF:$path`',
        );
      }
    }
  }
  for (final String ignored in expect.ignoredFiles) {
    _checkIgnoredFile(report, ignored, failures);
  }
  final List<String> record = _recordFor(report, expect.file, failures);
  if (record.isEmpty) return failures;
  final Map<int, int> hits = <int, int>{};
  final Set<int> branchLines = <int>{};
  final Set<String> uncalled = <String>{};
  final Set<String> seenFunctions = <String>{};
  int branches = 0;
  for (final String line in record) {
    if (line.startsWith('DA:')) {
      final List<String> parts = line.substring(3).split(',');
      if (parts.length >= 2) {
        final int? number = int.tryParse(parts[0]);
        final int? count = int.tryParse(parts[1]);
        if (number != null && count != null) hits[number] = count;
      }
    } else if (line.startsWith('FN:')) {
      final int comma = line.indexOf(',');
      if (comma > 3) seenFunctions.add(line.substring(comma + 1));
    } else if (line.startsWith('FNDA:')) {
      final int comma = line.indexOf(',');
      if (comma > 5) {
        final String name = line.substring(comma + 1);
        seenFunctions.add(name);
        if (line.startsWith('FNDA:0,')) uncalled.add(name);
      }
    } else if (line.startsWith('BRDA:')) {
      branches++;
      final int comma = line.indexOf(',');
      if (comma > 5) {
        final int? number = int.tryParse(line.substring(5, comma));
        if (number != null) branchLines.add(number);
      }
    }
  }
  for (final int n in expect.executed) {
    final int? count = hits[n];
    if (count == null || count <= 0) {
      failures.add(
        'executed line: expected `DA:$n,<n>` with n > 0 for ${expect.file}, '
        'found ${count == null ? 'no DA record' : 'DA:$n,$count'}',
      );
    }
  }
  for (final int n in expect.unexecuted) {
    if (hits[n] != 0) {
      failures.add(
        'unexecuted line: expected `DA:$n,0` for ${expect.file}, '
        'found ${hits[n] == null ? 'no DA record' : 'DA:$n,${hits[n]}'}',
      );
    }
  }
  for (final String name in expect.uncalled) {
    if (!uncalled.contains(name)) {
      failures.add(
        'uncalled function: expected `FNDA:0,$name` for ${expect.file}, '
        'found none',
      );
    }
  }
  for (final int n in expect.absentLines) {
    if (hits.containsKey(n)) {
      failures.add(
        'absent line: expected no `DA:$n,...` for ${expect.file}, '
        'found `DA:$n,${hits[n]}`',
      );
    }
    if (branchLines.contains(n)) {
      failures.add(
        'absent branch: expected no `BRDA:$n,...` for ${expect.file}',
      );
    }
  }
  for (final String name in expect.absentFunctions) {
    if (seenFunctions.contains(name)) {
      failures.add(
        'absent function: expected no `FN:`/`FNDA:` for $name in ${expect.file}',
      );
    }
  }
  if (branches == 0) {
    failures.add(
      'branch data: expected at least one `BRDA:` record for ${expect.file}, '
      'found none',
    );
  }
  return failures;
}

void _checkIgnoredFile(String report, String target, List<String> failures) {
  bool inside = false;
  for (final String raw in report.split('\n')) {
    final String line = raw.trimRight();
    if (line.startsWith('SF:')) {
      final String path = line.substring(3);
      inside = path == target || path.endsWith('/$target');
    } else if (line == 'end_of_record') {
      inside = false;
    } else if (inside) {
      final bool allowedEmptySummary =
          line == 'LF:0' ||
          line == 'LH:0' ||
          line == 'FNF:0' ||
          line == 'FNH:0' ||
          line == 'BRF:0' ||
          line == 'BRH:0';
      if (!allowedEmptySummary) {
        failures.add(
          'ignored file: expected no coverage data for $target, found `$line`',
        );
      }
    }
  }
}

/// The record lines of the `SF:` record for [file], or an empty list after
/// adding the reason to [failures].
List<String> _recordFor(String report, String file, List<String> failures) {
  final List<String> record = <String>[];
  bool inside = false;
  bool found = false;
  final List<String> others = <String>[];
  for (final String raw in report.split('\n')) {
    final String line = raw.trimRight();
    if (line.startsWith('SF:')) {
      final String path = line.substring(3);
      inside = path == file;
      found = found || inside;
      if (!inside) others.add(path);
    } else if (line == 'end_of_record') {
      inside = false;
    } else if (inside) {
      record.add(line);
    }
  }
  if (found) return record;
  final String? absolute = others
      .where((String p) => p.endsWith('/$file') || p.endsWith('\\$file'))
      .firstOrNull;
  failures.add(
    absolute != null
        ? 'workspace-relative SF: expected `SF:$file`, found `SF:$absolute`'
        : 'SF record: expected `SF:$file` (workspace-relative), found '
              '${others.isEmpty ? 'no SF record at all' : 'only ${others.join(', ')}'}',
  );
  return <String>[];
}
