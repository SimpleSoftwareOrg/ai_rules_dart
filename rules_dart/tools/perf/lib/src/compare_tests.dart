/// Compares what the same tests give under two settings: every target's
/// status, every test's result, the number of tests and what each test
/// printed, from Bazel's build events and the tests' `test.xml`.
library;

import 'dart:convert';

/// One test of a `test.xml`.
final class Case {
  /// A test [result] (`passed`, `skipped`, `failure` or `error`) with its
  /// [error] text (without stack frames unless asked for) and [output].
  const Case(this.result, {this.error = '', this.output = ''});

  /// `passed`, `skipped`, `failure` or `error`.
  final String result;

  /// The error and what came with it.
  final String error;

  /// What the test printed.
  final String output;
}

/// What one target gave under one setting.
final class TargetResult {
  /// Bazel's status ([status]) and the tests by `suite: name`.
  TargetResult(this.status, [Map<String, Case>? cases]) : cases = cases ?? {};

  /// `PASSED`, `FAILED`, `TIMEOUT`, `NOT BUILT`, ...
  String status;

  /// The tests, by `suite: name` (`#2` for a second test of one name).
  final Map<String, Case> cases;
}

/// A frame of a Dart or JavaScript stack trace. Two compilers never give the
/// same ones.
final _frame = RegExp(
  r'^\s*(at |\S+\s+\d+:\d+(\s|$)|<asynchronous suspension>)',
);

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&amp;', '&');

final _testCase = RegExp(
  r'<testcase\s([^>]*?)(?:/>|>(.*?)</testcase>)',
  dotAll: true,
);

String _attribute(String attributes, String name) => _unescape(
  RegExp('(?:^|\\s)$name="([^"]*)"').firstMatch(attributes)?.group(1) ?? '',
);

/// Adds the tests of the `test.xml` text [xml] to [cases]. Stack frames are
/// left out of the errors unless [traces].
void readTestXml(String xml, Map<String, Case> cases, {bool traces = false}) {
  for (final m in _testCase.allMatches(xml)) {
    final attributes = m.group(1)!;
    final body = m.group(2) ?? '';
    final base =
        '${_attribute(attributes, 'classname')}: '
        '${_attribute(attributes, 'name')}';
    var key = base;
    for (var n = 2; cases.containsKey(key); n++) {
      key = '$base #$n';
    }
    final failed = RegExp(
      r'<(failure|error)[^>]*?(?:/>|>(.*?)</\1>)',
      dotAll: true,
    ).firstMatch(body);
    final printed = RegExp(
      '<system-out>(.*?)</system-out>',
      dotAll: true,
    ).firstMatch(body);
    final error = _unescape(failed?.group(2) ?? '');
    cases[key] = Case(
      failed?.group(1) ?? (body.contains('<skipped') ? 'skipped' : 'passed'),
      error: traces
          ? error
          : error
                .split('\n')
                .where((l) => l.trim().isNotEmpty && !_frame.hasMatch(l))
                .join('\n'),
      output: _unescape(printed?.group(1) ?? ''),
    );
  }
}

/// The targets of a `--build_event_json_file` [events], with the tests of
/// every `test.xml` that [read] (given its URI) returns.
Map<String, TargetResult> readBuildEvents(
  Iterable<String> events,
  String Function(Uri uri) read, {
  bool traces = false,
}) {
  final targets = <String, TargetResult>{};
  for (final line in events) {
    if (line.trim().isEmpty) continue;
    final event = jsonDecode(line) as Map<String, Object?>;
    final id = event['id'] as Map<String, Object?>?;
    if (id == null) continue;
    final result = event['testResult'] as Map<String, Object?>?;
    if (id['testResult'] case {'label': final String label}
        when result != null) {
      final status = '${result['status']}';
      final target = targets.putIfAbsent(label, () => TargetResult('PASSED'));
      // The worst of the shards and attempts.
      if (status != 'PASSED' || target.status == 'NOT BUILT') {
        target.status = status;
      }
      for (final o in (result['testActionOutput'] as List<Object?>?) ?? []) {
        if (o case {'name': 'test.xml', 'uri': final String uri}) {
          readTestXml(read(Uri.parse(uri)), target.cases, traces: traces);
        }
      }
    }
    if (id['targetCompleted'] case {'label': final String label}) {
      final done = event['completed'] as Map<String, Object?>?;
      if (done?['success'] != true) {
        targets.putIfAbsent(label, () => TargetResult('NOT BUILT'));
      }
    }
  }
  return targets;
}

/// The first line in which [a] and [b] differ, as two indented lines.
String _firstDifference(String a, String b) {
  final x = a.split('\n');
  final y = b.split('\n');
  var i = 0;
  while (i < x.length && i < y.length && x[i] == y[i]) {
    i++;
  }
  String at(List<String> l) => i < l.length ? l[i] : '(nothing)';
  return '      line ${i + 1}\n      a: ${at(x)}\n      b: ${at(y)}';
}

/// Every difference between the settings [a] and [b], one entry each.
List<String> differences(
  Map<String, TargetResult> a,
  Map<String, TargetResult> b,
) {
  final out = <String>[];
  for (final label in {...a.keys, ...b.keys}.toList()..sort()) {
    final x = a[label];
    final y = b[label];
    if (x == null || y == null) {
      out.add('$label: only under ${x == null ? 'b' : 'a'}');
      continue;
    }
    if (x.status != y.status) {
      out.add('$label: status ${x.status} -> ${y.status}');
    }
    if (x.cases.length != y.cases.length) {
      out.add('$label: ${x.cases.length} tests -> ${y.cases.length} tests');
    }
    for (final name in {...x.cases.keys, ...y.cases.keys}) {
      final p = x.cases[name];
      final q = y.cases[name];
      final where = '$label $name';
      if (p == null || q == null) {
        out.add('$where: only under ${p == null ? 'b' : 'a'}');
        continue;
      }
      if (p.result != q.result) {
        out.add('$where: ${p.result} -> ${q.result}');
      }
      if (p.error != q.error) {
        out.add('$where: error\n${_firstDifference(p.error, q.error)}');
      }
      if (p.output != q.output) {
        out.add('$where: output\n${_firstDifference(p.output, q.output)}');
      }
    }
  }
  return out;
}
