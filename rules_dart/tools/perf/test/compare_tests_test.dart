import 'dart:convert';

import 'package:perf/src/compare_tests.dart';
import 'package:test/test.dart';

String _xml(List<String> cases) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n'
    '  <testsuite name="t">\n${cases.join('\n')}\n  </testsuite>\n'
    '</testsuites>\n';

String _case(String name, [String body = '']) =>
    '    <testcase name="$name" classname="t" time="0.001">$body</testcase>';

String _result(String label, String status) => jsonEncode({
  'id': {
    'testResult': {'label': label},
  },
  'testResult': {
    'status': status,
    'testActionOutput': [
      {'name': 'test.log', 'uri': 'file:///log'},
      {'name': 'test.xml', 'uri': 'file:///$status'},
    ],
  },
});

Map<String, Case> _read(String xml, {bool traces = false}) {
  final cases = <String, Case>{};
  readTestXml(xml, cases, traces: traces);
  return cases;
}

Map<String, TargetResult> _target(String xml, [String status = 'PASSED']) => {
  '//:t': TargetResult(status, _read(xml)),
};

void main() {
  test('reads results, output, names and repeated names', () {
    final cases = _read(
      _xml([
        _case('a &lt;b&gt;', '<system-out>x &amp; y\n</system-out>'),
        _case('s', '<skipped/>'),
        _case('f', '<failure message="m">m\nt.dart 3:1  main</failure>'),
        _case('e', '<error message="boom">boom</error>'),
        _case('e'),
      ]),
    );
    expect(cases.keys, ['t: a <b>', 't: s', 't: f', 't: e', 't: e #2']);
    expect(cases['t: a <b>']!.output, 'x & y\n');
    expect(cases.values.map((c) => c.result), [
      'passed',
      'skipped',
      'failure',
      'error',
      'passed',
    ]);
    expect(cases['t: f']!.error, 'm');
  });

  test('stack frames count only when asked for', () {
    final xml = _xml([
      _case(
        'f',
        '<failure message="m">Expected: 1\n'
            'org-dartlang-root:///src/t.dart 25:7   main.&lt;fn&gt;\n'
            '    at Object.foo (x.js:1:2)\n'
            '</failure>',
      ),
    ]);
    expect(_read(xml)['t: f']!.error, 'Expected: 1');
    expect(_read(xml, traces: true)['t: f']!.error, contains('main.<fn>'));
  });

  test('equal runs have no difference', () {
    final xml = _xml([_case('a', '<system-out>1\n</system-out>')]);
    expect(differences(_target(xml), _target(xml)), isEmpty);
  });

  test('a changed line of output is named', () {
    final found = differences(
      _target(_xml([_case('a', '<system-out>one\ntwo\n</system-out>')])),
      _target(_xml([_case('a', '<system-out>one\n2\n</system-out>')])),
    );
    expect(found.single, contains('//:t t: a: output'));
    expect(found.single, contains('line 2'));
    expect(found.single, contains('a: two'));
    expect(found.single, contains('b: 2'));
  });

  test('a changed result, message, count and status are all reported', () {
    final found = differences(
      _target(_xml([_case('a'), _case('gone')])),
      _target(
        _xml([_case('a', '<failure message="no">no</failure>')]),
        'FAILED',
      ),
    );
    expect(found, [
      '//:t: status PASSED -> FAILED',
      '//:t: 2 tests -> 1 tests',
      '//:t t: a: passed -> failure',
      startsWith('//:t t: a: error'),
      '//:t t: gone: only under a',
    ]);
  });

  test('a target that only one setting has is reported', () {
    expect(differences(_target(_xml([])), {}), ['//:t: only under a']);
  });

  test('build events give the status and the tests of each target', () {
    final targets = readBuildEvents([
      _result('//:s', 'PASSED'),
      _result('//:s', 'FAILED'),
      _result('//:s', 'PASSED'),
      jsonEncode({
        'id': {
          'targetCompleted': {'label': '//:broken'},
        },
        'aborted': {'reason': 'ANALYSIS_FAILURE'},
      }),
      jsonEncode({
        'id': {
          'targetCompleted': {'label': '//:s'},
        },
        'completed': {'success': true},
      }),
      '',
    ], (uri) => _xml([_case(uri.path)]));
    expect(targets['//:s']!.status, 'FAILED');
    expect(targets['//:s']!.cases, hasLength(3));
    expect(targets['//:broken']!.status, 'NOT BUILT');
    expect(targets['//:broken']!.cases, isEmpty);
  });
}
