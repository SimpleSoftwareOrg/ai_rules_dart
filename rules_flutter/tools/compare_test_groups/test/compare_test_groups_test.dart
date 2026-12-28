import 'dart:convert';
import 'dart:io';

import 'package:compare_test_groups/compare_test_groups.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

String _suite(String file, Map<String, String> tests) =>
    '<testsuite name="$file" tests="${tests.length}">'
    '${tests.entries.map((t) => '<testcase name="${t.key}" classname="$file">${t.value}</testcase>').join()}'
    '</testsuite>';

String _known(String section, String test) =>
    '$section:\n  a.dart:\n    why: shares a static\n    tests: ["$test"]\n';

const _failed = '<failure message="no">detail</failure>';
const _skipped = '<skipped/>';

void main() {
  late Directory folder;
  final out = StringBuffer();

  setUp(() {
    out.clear();
    folder = Directory.systemTemp.createTempSync('compare_test_groups');
    addTearDown(() => folder.deleteSync(recursive: true));
  });

  /// Writes the build events of targets by label: a name that starts with `g` is a group.
  void writeRun(Map<String, String?> targets) {
    final events = <Object>[];
    targets.forEach((name, suites) {
      final kind = name.startsWith('g')
          ? 'flutter_group_test rule'
          : 'flutter_test rule';
      events.add({
        'id': {
          'targetConfigured': {'label': '//:$name'},
        },
        'configured': {'targetKind': kind},
      });
      if (suites == null) return;
      final xml = File(p.join(folder.path, name, 'test.xml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('<testsuites>$suites</testsuites>');
      events.add({
        'id': {
          'testResult': {'label': '//:$name'},
        },
        'testResult': {
          'testActionOutput': [
            {'name': 'test.log', 'uri': 'file:///none'},
            {'name': 'test.xml', 'uri': '${xml.uri}'},
          ],
        },
      });
    });
    File(p.join(folder.path, 'events.json')).writeAsStringSync(
      events.map(jsonEncode).join('\n'),
    );
  }

  int compare([String? known]) {
    if (known != null) {
      File(p.join(folder.path, 'known.yaml')).writeAsStringSync(known);
    }
    return runCompareTestGroups(
      ['events.json', if (known != null) '--known=known.yaml'],
      folder: folder.path,
      out: out,
    );
  }

  test('the same results alone and in every group are accepted', () {
    final String a = _suite('a.dart', {
      'one': '',
      'two': _failed,
      'three': _skipped,
    });
    final String b = _suite('b.dart', {'one': ''});
    writeRun({'a': a, 'b': b, 'g': '$a$b', 'g_reverse': '$b$a'});
    expect(compare(), 0);
    expect('$out', contains('4 file runs in 2 group(s)'));
  });

  test('a test that fails alone and passes in a group is a problem', () {
    writeRun({
      'a': _suite('a.dart', {'one': _failed}),
      'g': _suite('a.dart', {'one': ''}),
    });
    expect(compare(), 1);
    expect(
      '$out',
      contains(
        'passes_only_in_group: a.dart "one": failed alone, passed in //:g',
      ),
    );
  });

  test('a test with no result alone does not pass in a group', () {
    writeRun({
      'a': _suite('a.dart', {'loading a.dart': _failed}),
      'g': _suite('a.dart', {'one': _skipped}),
    });
    expect(compare(), 1);
    expect('$out', contains('passes_only_in_group: a.dart "one"'));
  });

  test('a test that only fails in a group is a problem of its own kind', () {
    writeRun({
      'a': _suite('a.dart', {'one': '', 'two': ''}),
      'g': _suite('a.dart', {'one': _failed}),
    });
    expect(compare(), 1);
    expect(
      '$out',
      allOf(
        contains('differs_in_group: a.dart "one": passed alone, failed'),
        contains('differs_in_group: a.dart "two": passed alone, no result'),
        isNot(contains('passes_only_in_group')),
      ),
    );
  });

  test('a test that fails alone and does not run in a green group is one', () {
    writeRun({
      'a': _suite('a.dart', {'one': '', 'two': _failed}),
      'g': _suite('a.dart', {'one': ''}),
    });
    expect(compare(), 1);
    expect(
      '$out',
      contains(
        'passes_only_in_group: a.dart "two": failed alone, no result in //:g',
      ),
    );
  });

  test('a file that fails as a whole may name another test', () {
    writeRun({
      'a': _suite('a.dart', {'(setUpAll)': _failed}),
      'b': _suite('b.dart', {}),
      'g':
          _suite('a.dart', {'one': _failed}) +
          _suite('b.dart', {'b.dart': _failed}),
    });
    expect(compare(), 0);
  });

  test('a listed test is accepted for its kind of difference only', () {
    writeRun({
      'a': _suite('a.dart', {'one': _failed}),
      'g': _suite('a.dart', {'one': ''}),
    });
    expect(compare(_known('passes_only_in_group', 'one')), 0);
    expect(compare(_known('differs_in_group', 'one')), 1);
  });

  test('another test of a listed file is a problem', () {
    writeRun({
      'a': _suite('a.dart', {'one': _failed, 'two': _failed}),
      'g': _suite('a.dart', {'one': '', 'two': ''}),
    });
    expect(compare(_known('passes_only_in_group', 'one')), 1);
    expect('$out', contains('passes_only_in_group: a.dart "two"'));
    expect('$out', isNot(contains('"one"')));
  });

  test('tests of one name are compared one by one', () {
    String twice(String first, String second) =>
        '''
<testsuite name="a.dart">
  <testcase name="one">$first</testcase>
  <testcase name="one">$second</testcase>
</testsuite>''';
    writeRun({'a': twice(_failed, _failed), 'g': twice(_failed, '')});
    expect(compare(), 1);
    expect('$out', contains('a.dart "one #2": failed alone, passed in //:g'));
    writeRun({'a': twice(_failed, _failed), 'g': twice('', _failed)});
    expect(compare(_known('passes_only_in_group', 'one #2')), 1);
    expect('$out', contains('a.dart "one": failed alone, passed in //:g'));
  });

  test('a list entry without a difference must go', () {
    final String a = _suite('a.dart', {'one': ''});
    writeRun({'a': a, 'g': a});
    expect(compare(_known('passes_only_in_group', 'one')), 1);
    expect('$out', contains('take it off the list'));
  });

  test('a list entry says why and names the tests', () {
    for (final String known in [
      'differs_in_group:\n  a.dart:\n',
      'differs_in_group:\n  a.dart: a reason for the whole file\n',
      'differs_in_group:\n  a.dart: {why: x}\n',
      'differs_in_group:\n  a.dart: {tests: [one]}\n',
      _known('typo', 'one'),
    ]) {
      expect(
        () => parseKnownDifferences(known),
        throwsA(isA<CompareException>()),
        reason: known,
      );
    }
  });

  test('a file of a group that did not run alone is a problem', () {
    writeRun({
      'g': _suite('a.dart', {'one': ''}),
    });
    expect(compare(), 1);
    expect('$out', contains('a.dart: ran in //:g and not alone'));
  });

  test('a target without a result stops the comparison', () {
    writeRun({
      'a': null,
      'g': _suite('a.dart', {'one': ''}),
    });
    expect(compare(), 2);
    expect('$out', contains('no test result of //:a'));
  });

  test('a run without a group stops the comparison', () {
    writeRun({
      'a': _suite('a.dart', {'one': ''}),
    });
    expect(compare(), 2);
  });

  test('two tests of one name keep a result each', () {
    const xml = '''
<testsuite name="a &lt;b&gt;">
  <testcase name="x &quot;y&quot;"><failure message="m">d</failure></testcase>
  <testcase name="x &quot;y&quot;"/>
</testsuite>''';
    expect(parseTestXml(xml), {
      'a <b>': {'x "y"': TestStatus.failed, 'x "y" #2': TestStatus.passed},
    });
  });
}
