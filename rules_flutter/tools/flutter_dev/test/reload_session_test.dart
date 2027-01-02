// The steps of the session that compares the two compile servers, and how it compares them.
import 'dart:io';

import 'package:flutter_dev/src/agent_e2e.dart' show AgentE2eOptions;
import 'package:flutter_dev/src/reload_session.dart';
import 'package:test/test.dart';

StepResult _result({
  bool worked = true,
  List<String> tree = const <String>['Panel'],
  List<String> values = const <String>['1'],
}) => (worked: worked, message: '', tree: tree, values: values);

void main() {
  test('each step finds the text that it edits', () {
    Map<String, String> sources = panelSources;
    for (final Step step in reloadSteps) {
      final Map<String, String> after = edited(sources, step);
      if (step.edits.isNotEmpty) {
        expect(after, isNot(sources), reason: step.name);
      }
      sources = after;
    }
    expect(reloadSteps.length, greaterThan(50));
  });

  test(
    'without a compiler for the Dart version it fails, unless that is allowed',
    () async {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'reload_session',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final flutter = '${tmp.path}/bin/flutter';
      File(flutter).createSync(recursive: true);
      File('${tmp.path}/bin/cache/dart-sdk/version')
        ..createSync(recursive: true)
        ..writeAsStringSync('3.12.9\n');
      for (final mayHaveNone in <bool>[false, true]) {
        final err = StringBuffer();
        final int code = await runReloadSession(
          AgentE2eOptions.parse(
            <String>['--device=linux', '--target=//:app', '--flutter=$flutter'],
            environment: const <String, String>{},
            currentDirectory: tmp.path,
          ),
          mayHaveNone: mayHaveNone,
          environment: const <String, String>{},
          out: err,
          err: err,
        );
        expect(code, mayHaveNone ? 0 : 1);
        expect('$err', contains('no reload compiler for Dart 3.12.9'));
      }
    },
  );

  test('the panel takes the place of the temporary folder', () {
    const main = r'''
import 'marks.dart';
  Text('temp: $_tempDir'),
''';
    expect(
      mainWithPanel(main),
      "import 'marks.dart';\nimport 'panel.dart';\n  const Panel(),\n",
    );
    expect(() => mainWithPanel('void main() {}'), throwsStateError);
  });

  test('a tree is read without the numbers of one run', () {
    List<String> lines(String dir, String hash, int id) => treeLines(
      <String, Object?>{
        'description': 'Panel',
        'valueId': 'inspector-$id',
        'creationLocation': <String, Object?>{
          'file': 'file://$dir/work/lib/main.dart',
          'line': 3,
          'column': 7,
        },
        'children': <Object?>[
          <String, Object?>{
            'description': 'Text-[GlobalKey#$hash]',
            'textPreview': 'panel 0',
          },
        ],
      },
      '$dir/work',
    );
    expect(lines('/a', '0af31', 4), <String>[
      'Panel (lib/main.dart:3:7)',
      ' Text-[GlobalKey#] "panel 0"',
    ]);
    expect(lines('/b', 'ffe20', 9), lines('/a', '0af31', 4));
    expect(
      treeLines(<String, Object?>{
        'description': 'Panel',
        'creationLocation': <String, Object?>{
          'file': 'org-dartlang-app:///lib/main.dart',
          'line': 3,
          'column': 7,
        },
      }, '/a/work'),
      <String>['Panel (lib/main.dart:3:7)'],
    );
  });

  test('a step differs in its answer, in what it shows or in a value', () {
    expect(stepDifferences(_result(), _result()), isEmpty);
    expect(
      stepDifferences(_result(), _result(worked: false)),
      <String>['the reload worked with stock and failed with rules'],
    );
    expect(
      stepDifferences(
        _result(),
        _result(tree: <String>['Panel', ' Text'], values: <String>['2']),
      ),
      <String>[
        'tree 1: stock: null, rules:  Text',
        'value 0: stock: 1, rules: 2',
      ],
    );
  });
}
