// A package in the `deps` of a `dart_build_runner` target that its
// `pubspec.yaml` does not name is in the build all the same, and an edit in it
// reaches a worker that keeps the build state as it reaches a run without one.
// So does a package that only a library of the same package depends on, or that
// nothing says anything about.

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

  for (final (title, targetDeps) in [
    (
      'a library of the same package depends on it',
      ['=model', '=json_annotation', 'model=extra'],
    ),
    ('nothing says what depends on it', ['=json_annotation']),
  ]) {
    test('a package is read when $title', () async {
      package
        ..targetDeps = targetDeps
        ..write('model/lib/item.dart', _model('Power', useExtra: true));
      final worker = await package.startWorker();
      addTearDown(worker.close);

      for (final value in ['on', 'off']) {
        package.write('extra/lib/extra.dart', _extra('text', value));
        final answer = await worker.build();
        expect(answer.exitCode, 0, reason: answer.log);
        expect(answer.generated, contains("Power.$value: '$value'"));
        expect(answer.generated, package.buildWithoutWorker().generated);
      }
    });
  }

  test('a package nothing says anything about is read when it gets its first '
      'file', () async {
    package
      ..targetDeps = ['=json_annotation']
      ..write('model/lib/item.dart', _model('int'));
    final worker = await package.startWorker();
    addTearDown(worker.close);
    final first = await worker.build();
    expect(first.exitCode, 0, reason: first.log);

    package
      ..write('extra/lib/extra.dart', _extra('text', 'on'))
      ..write('model/lib/item.dart', _model('Power', useExtra: true));
    final answer = await worker.build();
    expect(answer.exitCode, 0, reason: answer.log);
    expect(answer.generated, contains("Power.on: 'on'"));
    expect(answer.generated, package.buildWithoutWorker().generated);
  });

  test('a builder package the pubspec does not name does not run', () {
    // As in a stock build: `auto_apply: dependents` goes by the pubspec.
    final plain = Workspace(
      ['json_serializable'],
      targetDeps: ['=json_serializable', '=json_annotation'],
    );
    addTearDown(plain.delete);
    plain
      ..write('model/pubspec.yaml', '''
name: model
environment:
  sdk: ^3.13.0
dependencies:
  json_annotation: ^4.12.0
''')
      ..write('json_serializable/lib/any.dart', '')
      ..write('model/lib/item.dart', _model('int'));
    for (final targetDeps in [
      plain.targetDeps,
      ['=json_annotation'],
    ]) {
      plain.targetDeps = targetDeps;
      final answer = plain.buildWithoutWorker();
      expect(answer.exitCode, 1);
      expect(answer.log, contains('No builder wrote `lib/item.g.dart`'));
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
