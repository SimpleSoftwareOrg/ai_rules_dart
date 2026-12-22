// A failed `setUpAll` or `tearDownAll`, and errors that arrive late, under
// `flutter_test` as under stock `flutter test`: the expected cases are what
// Flutter 3.47.9 runs for the same files.
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// Runs the fixture target named by [variable]: its exit code, its log and the
/// cases of its `test.xml`, each with whether it failed.
Future<({int exitCode, String log, Map<String, bool> cases})> _run(
  String variable,
) async {
  final runfiles = Runfiles.create();
  final launch = jsonDecode(
    File(runfiles.rlocation(Platform.environment[variable]!))
        .readAsStringSync(),
  ) as Map<String, Object?>;
  final scratch = Directory.systemTemp.createTempSync(variable);
  addTearDown(() => scratch.deleteSync(recursive: true));
  final xml = File('${scratch.path}/test.xml');
  final result = await Process.run(
    runfiles.rlocation(launch['executable']! as String),
    const [],
    environment: {
      ...(launch['environment']! as Map).cast<String, String>(),
      'XML_OUTPUT_FILE': xml.path,
    },
  );
  final log = '${result.stdout}${result.stderr}';
  expect(xml.existsSync(), isTrue, reason: log);
  return (
    exitCode: result.exitCode,
    log: log,
    cases: {
      for (final RegExpMatch match in RegExp(
        r'<testcase name="([^"]*)"[^>]*?(?:/>|>([\s\S]*?)</testcase>)',
      ).allMatches(xml.readAsStringSync()))
        match[1]!: RegExp('<(error|failure)[ >]').hasMatch(match[2] ?? ''),
    },
  );
}

/// The `ran: ...` lines of [log], in order.
List<String> _ran(String log) => [
  for (final RegExpMatch match in RegExp(
    r'^ran: (.*?)\r?$',
    multiLine: true,
  ).allMatches(log))
    match[1]!,
];

void main() {
  test('a group whose setUpAll failed runs its tearDownAll only', () async {
    final run = await _run('FIXTURES');
    expect(run.exitCode, isNot(0));
    expect(_ran(run.log), [
      'failing setUpAll tearDownAll',
      'passing setUpAll 1',
      'kept',
      'outer setUpAll',
      'beside',
      'last',
    ]);
    expect(run.cases, {
      'failing setUpAll (setUpAll)': true,
      'passing setUpAll one': false,
      'passing setUpAll two': false,
      'failing tearDownAll kept': false,
      'failing tearDownAll (tearDownAll)': true,
      'outer failing inner (setUpAll)': true,
      'outer beside': false,
      'skipped one': false,
      'skipped inner two': false,
      'last': false,
    });
    expect(run.log, contains('SKIP  skipped one (not now)'));
    expect(run.log, contains('SKIP  skipped inner two (not now)'));
  });

  test('a failed setUpAll at the top of the file runs no test', () async {
    final run = await _run('TOP');
    expect(run.exitCode, isNot(0));
    expect(_ran(run.log), ['top tearDownAll']);
    expect(run.cases, {'(setUpAll)': true});
  });

  test('an error that arrives late fails the case it came from', () async {
    final run = await _run('LATE');
    expect(run.exitCode, isNot(0));
    expect(_ran(run.log), [
      'setUpAll',
      'test',
      'same name',
      'setUp',
      'tearDown',
      'tearDownAll',
      'testWidgets',
    ]);
    expect(run.cases, {
      'setup_all/late_test.dart': true,
      'setUpAll (setUpAll)': true,
      'setUpAll waits': false,
      'test arms': true,
      'test waits': false,
      // Two tests of one name: the failed first is filed last.
      'same name arms': true,
      'same name waits': false,
      'setUp inner arms': true,
      'setUp waits': false,
      'tearDown inner arms': true,
      'tearDown waits': false,
      'tearDownAll inner arms': false,
      'tearDownAll inner (tearDownAll)': true,
      'tearDownAll waits': false,
      'testWidgets arms': true,
      'testWidgets waits': false,
      'last arms': true,
    });
    // One failure for the two tests of one name.
    expect(run.log, contains('9 passed, 9 failed'));
  });

  test('an error after everything had ended is logged only', () async {
    final run = await _run('AFTER');
    expect(run.exitCode, 0, reason: run.log);
    expect(
      run.log,
      contains(
        'Error after everything in the file had ended, not counted: arms: ',
      ),
    );
    expect(run.cases, {'arms': false});
  });
}
