// A package in the `deps` of a `dart_build_runner` target that its
// `pubspec.yaml` does not name is in the build all the same, and an edit in it
// reaches a worker that keeps the build state as it reaches a run without one.
// A package nothing leads to fails with its name.

import 'package:test/test.dart';

import 'harness.dart';

void main() {
  late Workspace package;

  setUp(
    () => package = Workspace(
      ['extra'],
      targetDeps: ['=extra', '=json_annotation'],
    )..writePubspec('model'),
  );
  tearDown(() => package.delete());

  test('an edit in a dependency the pubspec does not name keeps the worker '
      'building', () async {
    package
      ..write('model/lib/item.dart', _model('int'))
      ..write('extra/lib/extra.dart', _extra('first', 'on'));
    final worker = await package.startWorker();
    addTearDown(worker.close);

    final first = await worker.build();
    expect(first.exitCode, 0, reason: first.log);
    expect(first.generated, contains("count: (json['count'] as num).toInt()"));
    for (final text in ['second', 'third', 'fourth']) {
      package.write('extra/lib/extra.dart', _extra(text, 'on'));
      final next = await worker.build();
      expect(next.exitCode, 0, reason: next.log);
      expect(next.generated, first.generated);
    }

    // The build state is still good for an edit that counts.
    package
      ..write('extra/lib/extra.dart', _extra('fifth', 'on'))
      ..write('model/lib/item.dart', _model('String'));
    final edited = await worker.build();
    expect(edited.exitCode, 0, reason: edited.log);
    expect(edited.generated, contains("count: json['count'] as String"));
    expect(edited.generated, package.buildWithoutWorker().generated);
  });

  test('an edit in a type of such a dependency changes the generated file '
      'with and without a worker', () async {
    package.write('model/lib/item.dart', _model('Power', useExtra: true));
    final worker = await package.startWorker();
    addTearDown(worker.close);

    for (final value in ['on', 'off', 'standby']) {
      package.write('extra/lib/extra.dart', _extra('text', value));
      final answer = await worker.build();
      final fresh = package.buildWithoutWorker();
      expect(fresh.exitCode, 0, reason: fresh.log);
      expect(fresh.generated, contains("Power.$value: '$value'"));
      expect(answer.exitCode, 0, reason: answer.log);
      expect(answer.generated, fresh.generated);
    }
  });

  test('a package that nothing leads to fails with its name', () async {
    package
      ..write('model/lib/item.dart', _model('int'))
      ..write('extra/lib/extra.dart', _extra('text', 'on'))
      ..targetDeps = const [];
    final worker = await package.startWorker();
    addTearDown(worker.close);

    for (final answer in [
      await worker.build(),
      await worker.build(),
      package.buildWithoutWorker(),
    ]) {
      expect(answer.exitCode, 1);
      expect(answer.generated, isNull);
      expect(answer.log, contains('The files of package `extra` are inputs'));
      expect(
        answer.log,
        contains('`dependencies` in the `pubspec.yaml` of `model`'),
      );
    }
  });
}

String _model(String type, {bool useExtra = false}) =>
    '''
import 'package:json_annotation/json_annotation.dart';
${useExtra ? "import 'package:extra/extra.dart';" : ''}

part 'item.g.dart';

@JsonSerializable()
class Item {
  Item({required this.count});
  final $type count;
}
''';

String _extra(String text, String value) =>
    '''
String label() => '$text';

enum Power { $value }
''';
