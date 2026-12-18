// Tests `--unused-inputs-out` and `--outline-dir` in `dart_build_runner`,
// both one-shot and in a persistent worker.

import 'dart:io';

import 'package:test/test.dart';

import 'harness.dart';

void main() {
  late Workspace workspace;

  setUp(() {
    workspace =
        Workspace(
            ['core', 'unused_pkg'],
            targetDeps: ['=core', '=unused_pkg', '=json_annotation'],
          )
          ..useDepIn = true
          ..recordUnusedInputs = true
          ..writePubspec('model', dependencies: ['core', 'unused_pkg']);
  });
  tearDown(() => workspace.delete());

  test('reports unread dep inputs and keeps read ones across worker builds', () async {
    workspace
      ..write('core/lib/used.dart', 'class Used { int count = 0; }\n')
      ..write('core/lib/unread.dart', 'class Unread { int x = 0; }\n')
      ..write('core/lib/data.txt', 'hello\n')
      ..write('unused_pkg/lib/other.dart', 'class Other { int y = 0; }\n')
      ..write('model/lib/item.dart', _item('used'));

    // One-shot build.
    final Answer fresh = workspace.buildWithoutWorker();
    expect(fresh.exitCode, 0, reason: fresh.log);
    final List<String> freshUnused = workspace.lastUnusedInputs();
    expect(
      freshUnused,
      contains('${workspace.root.path}/core/lib/unread.dart'),
    );
    expect(freshUnused, contains('${workspace.root.path}/core/lib/data.txt'));
    expect(
      freshUnused,
      contains('${workspace.root.path}/unused_pkg/lib/other.dart'),
    );
    expect(
      freshUnused,
      isNot(contains('${workspace.root.path}/core/lib/used.dart')),
    );
    expect(
      freshUnused,
      isNot(contains('${workspace.root.path}/model/lib/item.dart')),
    );

    // Worker build 1: same unused set.
    final Worker worker = await workspace.startWorker();
    addTearDown(worker.close);
    final Answer w1 = await worker.build();
    expect(w1.exitCode, 0, reason: w1.log);
    final List<String> w1Unused = workspace.lastUnusedInputs();
    expect(w1Unused, contains('${workspace.root.path}/core/lib/unread.dart'));
    expect(
      w1Unused,
      isNot(contains('${workspace.root.path}/core/lib/used.dart')),
    );

    // Worker build 2: edit root model (still uses core/lib/used.dart without
    // changing core/lib/used.dart); core/lib/used.dart must stay out of unused.
    workspace.write('model/lib/item.dart', _item('used', extraField: true));
    final Answer w2 = await worker.build();
    expect(w2.exitCode, 0, reason: w2.log);
    expect(w2.generated, contains('extra'));
    final List<String> w2Unused = workspace.lastUnusedInputs();
    expect(w2Unused, contains('${workspace.root.path}/core/lib/unread.dart'));
    expect(
      w2Unused,
      isNot(contains('${workspace.root.path}/core/lib/used.dart')),
    );

    // Worker build 3: root now imports core/lib/unread.dart -> no longer unused.
    workspace.write('model/lib/item.dart', _item('unread'));
    final Answer w3 = await worker.build();
    expect(w3.exitCode, 0, reason: w3.log);
    expect(w3.generated, contains("'x'"));
    final List<String> w3Unused = workspace.lastUnusedInputs();
    expect(
      w3Unused,
      isNot(contains('${workspace.root.path}/core/lib/unread.dart')),
    );
  });

  test('never marks dep pubspec.yaml or build.yaml as unused', () async {
    workspace
      ..write('unused_pkg/pubspec.yaml', 'name: unused_pkg\n')
      ..write(
        'unused_pkg/build.yaml',
        'targets:\n  \$default:\n    auto_apply_builders: false\n',
      )
      ..write('unused_pkg/lib/other.dart', 'class Other {}\n')
      ..write('core/lib/used.dart', 'class Used { int count = 0; }\n')
      ..write('model/lib/item.dart', _item('used'));

    final Answer res = workspace.buildWithoutWorker();
    expect(res.exitCode, 0, reason: res.log);
    final List<String> unused = workspace.lastUnusedInputs();
    expect(
      unused,
      isNot(contains('${workspace.root.path}/unused_pkg/pubspec.yaml')),
    );
    expect(
      unused,
      isNot(contains('${workspace.root.path}/unused_pkg/build.yaml')),
    );
    expect(
      unused,
      contains('${workspace.root.path}/unused_pkg/lib/other.dart'),
    );
  });

  test(
    'outline-dir maps outlined dependency files to package assets',
    () async {
      final broDir = Directory('${workspace.root.path}/core_bro/lib')
        ..createSync(recursive: true);
      final File broFile = File('${broDir.path}/used.dart')
        ..writeAsStringSync(
          "class Used { int count = 0; String label() { throw ''; } }\n",
        );
      workspace
        ..outlineDirs['core'] = '${workspace.root.path}/core_bro'
        ..extraDepInputs.add(broFile.path)
        ..write('model/lib/item.dart', _item('used'));

      final Worker worker = await workspace.startWorker();
      addTearDown(worker.close);
      final Answer res = await worker.build();
      expect(res.exitCode, 0, reason: res.log);
      expect(res.generated, contains("'count'"));
      expect(workspace.lastUnusedInputs(), isNot(contains(broFile.path)));
    },
  );
}

String _item(String coreFile, {bool extraField = false}) =>
    '''
import 'package:core/$coreFile.dart';
import 'package:json_annotation/json_annotation.dart';

part 'item.g.dart';

@JsonSerializable()
class Item extends ${coreFile == 'used' ? 'Used' : 'Unread'} {
  Item();
${extraField ? '  int extra = 0;\n' : ''}}
''';
