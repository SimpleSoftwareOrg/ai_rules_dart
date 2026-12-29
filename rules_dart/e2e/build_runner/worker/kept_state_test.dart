// A worker keeps the build state of its targets, and the targets share what the
// analyzer computed. It writes what a run without a worker writes, after any
// order of targets, edits, added files and removed files.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rules_dart_build_runner/worker_protocol.dart' show blake3Of;
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  late Workspace workspace;

  setUp(() {
    workspace = Workspace(
      ['extra', 'mid', 'core'],
      targetDeps: [
        for (final name in ['', 'mid']) ...['$name=extra', '$name=core'],
        '=mid',
        '=json_annotation',
      ],
    );
    for (final target in _targets) {
      workspace.writePubspec(target, dependencies: ['extra', 'mid', 'core']);
    }
    // In one target, `mid` imports a package that is not there at all.
    workspace.withheld[_targets.last] = {'core'};
  });
  tearDown(() => workspace.delete());

  Future<void> check(
    Worker worker,
    String target,
    Answer fresh,
    String step,
  ) async {
    final kept = await worker.build(target);
    final reason = '$step\nworker: ${kept.log}\nno worker: ${fresh.log}';
    final analysis = Platform.environment['ANALYSIS'];
    expect(kept.log, contains('analysis $analysis'), reason: reason);
    expect(kept.exitCode, fresh.exitCode, reason: reason);
    expect(kept.generated, fresh.generated, reason: reason);
  }

  test(
    'a file removed before anything read it is read when it is back',
    () async {
      workspace
        ..write('extra/lib/extra.dart', _extra('e1'))
        ..write('mid/lib/mid.dart', _mid('core', 'm1'))
        ..write('core/lib/core.dart', _core('c1'))
        ..write('model/lib/item.dart', _item('extra'));
      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      final steps = <String, void Function()>{
        'before': () {},
        'removed': () => workspace.remove('core/lib/core.dart'),
        'imported': () => workspace.write('model/lib/item.dart', _item('mid')),
        'back': () => workspace.write('core/lib/core.dart', _core('c2')),
        'edited': () => workspace.write('core/lib/core.dart', _core('c3')),
      };
      for (final MapEntry(key: step, value: change) in steps.entries) {
        change();
        final fresh = workspace.buildWithoutWorker();
        expect(fresh.exitCode, 0, reason: fresh.log);
        await check(worker, 'model', fresh, step);
        if (step == 'back') expect(fresh.generated, contains('c2'));
        if (step == 'edited') expect(fresh.generated, contains('c3'));
      }
    },
  );

  // Bazel looks at a file, it is saved, the worker reads it, and it is put back.
  test('a file saved or gone while a build runs is read again', () async {
    workspace
      ..write('extra/lib/extra.dart', _extra('e'))
      ..write('mid/lib/mid.dart', _mid('core', 'm1'))
      ..write('core/lib/core.dart', _core('c1'))
      ..write('model/lib/helper.dart', _helper('h1'));
    final worker = await workspace.startWorker();
    addTearDown(worker.close);
    var edits = 0;
    for (final (what, base, path, seen, late) in [
      ('source', 'mid', 'model/lib/item.dart', _item('core'), _item('extra')),
      ('dependency', 'core', 'core/lib/core.dart', _core('c2'), _core('c3')),
      ('part', 'helper', 'model/lib/helper.dart', _helper('h2'), _helper('h3')),
      ('options', 'core', 'model/build.yaml', _options(false), _options(true)),
      (
        'options of a dependency',
        'core',
        'core/build.yaml',
        _options(false),
        _options(true),
      ),
      // Only the runner itself reads this one, and only once.
      (
        'pubspec of a dependency',
        'core',
        'core/pubspec.yaml',
        _pubspec('core', const ['extra']),
        _pubspec('core', const ['extra', 'json_annotation']),
      ),
    ]) {
      for (final gone in [false, true]) {
        final step = '$what, ${gone ? 'gone' : 'saved'}';
        workspace.write('model/lib/item.dart', _item(base));
        if (path != 'model/lib/item.dart') workspace.write(path, late);
        final before = await worker.build();
        expect(before.log, contains('state kept'), reason: step);

        workspace.write(path, seen);
        final sent = worker.digests();
        if (gone) {
          File('${workspace.root.path}/$path').deleteSync();
        } else {
          workspace.write(path, late);
        }
        final during = await worker.build('model', sent);
        expect(during.log, isNot(contains('state kept')), reason: step);
        workspace.write(path, seen);

        workspace.write('extra/lib/extra.dart', _extra('e${++edits}'));
        final fresh = workspace.buildWithoutWorker();
        expect(fresh.exitCode, 0, reason: fresh.log);
        await check(worker, 'model', fresh, step);
      }
    }
  });

  test('with BLAKE3 digests a target keeps its state too, but none of a file '
      'saved while a build runs', () async {
    const item = 'model/lib/item.dart';
    workspace
      ..write('extra/lib/extra.dart', _extra('e1'))
      ..write('core/lib/core.dart', _core('c1'))
      ..write(item, _item('extra'));
    final worker = await workspace.startWorker();
    addTearDown(worker.close);
    Future<Answer> build() =>
        worker.build('model', worker.digests('model', blake3Of));
    expect((await build()).log, contains('state kept'));

    workspace.write(item, _item('core'));
    final sent = worker.digests('model', blake3Of);
    workspace.write(item, _item('extra'));
    final during = await worker.build('model', sent);
    expect(during.log, isNot(contains('state kept')));
    workspace.write(item, _item('core'));

    workspace.write('core/lib/core.dart', _core('c2'));
    final fresh = workspace.buildWithoutWorker();
    final after = await build();
    expect(after.exitCode, 0, reason: after.log);
    expect(after.generated, contains('c2'));
    expect(after.generated, fresh.generated);
    expect(after.log, contains('state kept'));
  });

  test('without a digest of a file a target keeps no state', () async {
    workspace
      ..write('extra/lib/extra.dart', _extra('e1'))
      ..write('model/lib/item.dart', _item('extra'));
    final worker = await workspace.startWorker();
    addTearDown(worker.close);
    for (final digest in ['', base64.encode(List.filled(64, 0x61))]) {
      final sent = worker.digests().map((path, _) => MapEntry(path, digest));
      final answer = await worker.build('model', sent);
      expect(answer.exitCode, 0, reason: answer.log);
      expect(answer.log, isNot(contains('state kept')));
    }
  });

  test('a changed SDK counts for every target', () async {
    // The type of `shade` is inferred from the SDK, so what the analyzer
    // computes for `extra` differs while no file of a package does.
    workspace.write('extra/lib/extra.dart', '''
import 'dart:ui';

class Extra { var shade = Color().shade; }
''');
    for (final target in ['model', 'other']) {
      workspace.write('$target/lib/item.dart', _item('extra'));
    }
    final summary = File('${workspace.root.path}/sdk.sum');
    workspace.sdkSummary = summary;
    final worker = await workspace.startWorker();
    addTearDown(worker.close);

    for (final (type, targets) in [
      ('String', ['model']),
      ('bool', ['other', 'model']),
      ('String', ['model', 'other']),
    ]) {
      workspace.writeSdkSummary(
        summary,
        'library dart.ui;\n\nclass Color { $type? shade; }\n',
      );
      for (final target in targets) {
        final fresh = workspace.buildWithoutWorker(target);
        expect(fresh.exitCode, 0, reason: fresh.log);
        expect(fresh.generated, contains("json['shade'] as $type?"));
        await check(worker, target, fresh, '$type for $target');
      }
    }
  });

  test('an SDK summary saved while a build runs is read again', () async {
    workspace.write('extra/lib/extra.dart', '''
import 'dart:ui';

class Extra { var shade = Color().shade; }
''');
    for (final target in ['model', 'other']) {
      workspace.write('$target/lib/item.dart', _item('extra'));
    }
    final summary = File('${workspace.root.path}/sdk.sum');
    Uint8List summaryWith(String type) {
      workspace.writeSdkSummary(
        summary,
        'library dart.ui;\n\nclass Color { $type? shade; }\n',
      );
      return summary.readAsBytesSync();
    }

    final late = summaryWith('bool');
    final seen = summaryWith('String');
    workspace.sdkSummary = summary;
    final worker = await workspace.startWorker();
    addTearDown(worker.close);

    final sent = worker.digests();
    summary.writeAsBytesSync(late);
    final during = await worker.build('model', sent);
    expect(during.generated, contains("json['shade'] as bool?"));
    expect(during.log, isNot(contains('state kept')));
    summary.writeAsBytesSync(seen);

    for (final target in ['model', 'other', 'model']) {
      final fresh = workspace.buildWithoutWorker(target);
      expect(fresh.exitCode, 0, reason: fresh.log);
      expect(fresh.generated, contains("json['shade'] as String?"));
      await check(worker, target, fresh, target);
    }
  });

  // Outside of one Bazel ends the worker with its request. To hash the summary
  // costs as much as half of a small target.
  for (final (folder, compares) in [
    ('execroot/_main', false),
    ('sandbox/_main', true),
  ]) {
    test('in $folder the SDK summary is ${compares ? '' : 'not '}compared '
        'with its digest', () async {
      workspace
        ..write('model/lib/item.dart', _item('extra'))
        ..write('other/lib/item.dart', _item('extra'))
        ..write('extra/lib/extra.dart', _extra('e1'));
      final worker = await workspace.startWorker(
        at: Directory('${workspace.root.path}/$folder')
          ..createSync(recursive: true),
      );
      addTearDown(worker.close);
      final sent = worker.digests();
      final right = await worker.build('model', sent);
      expect(right.log, contains('state kept'));

      final other = await worker.build('other', {
        ...worker.digests('other'),
        workspace.sdkSummaryPath: sent.values.first,
      });
      expect(other.exitCode, 0, reason: other.log);
      expect(other.log.contains('state kept'), !compares, reason: other.log);
    });
  }

  test(
    'an edit in a body that moves the members counts for every target',
    () async {
      // json_serializable orders inherited fields by where each stands in its
      // file. Such an edit leaves the interface of `core` as it was, and stock
      // `build_runner` writes another file.
      String core(String text) =>
          "String label() => '$text';\nmixin Core { int? named; }\n";
      workspace
        ..write('core/lib/core.dart', core('short'))
        ..write(
          'extra/lib/extra.dart',
          "String other() => 'a longer text';\nmixin Extra { int? tagged; }\n",
        );
      for (final target in ['model', 'other']) {
        workspace.write('$target/lib/item.dart', '''
import 'package:core/core.dart';
import 'package:extra/extra.dart';
import 'package:json_annotation/json_annotation.dart';

part 'item.g.dart';

@JsonSerializable()
class Item with Core, Extra {}
''');
      }
      final worker = await workspace.startWorker();
      addTearDown(worker.close);

      for (final (text, first, second, targets) in [
        ('short', 'named', 'tagged', ['model']),
        ('a very much longer text', 'tagged', 'named', ['other', 'model']),
        ('short', 'named', 'tagged', ['model', 'other']),
      ]) {
        workspace.write('core/lib/core.dart', core(text));
        for (final target in targets) {
          final fresh = workspace.buildWithoutWorker(target);
          expect(fresh.exitCode, 0, reason: fresh.log);
          expect(
            fresh.generated,
            matches(RegExp("'$first':.*'$second':", dotAll: true)),
          );
          await check(worker, target, fresh, '"$text" for $target');
        }
      }
    },
  );

  test('an edited annotation of a primary const class counts', () async {
    // The value of the annotation is an initializer that no member with
    // `const` in front stands beside.
    String core(String name) =>
        "import 'package:json_annotation/json_annotation.dart';\n"
        'class const Renamed() extends JsonKey {\n'
        '  @override\n'
        "  final String name = '$name';\n"
        '}\n';
    for (final target in ['model', 'other']) {
      workspace.write('$target/lib/item.dart', '''
import 'package:json_annotation/json_annotation.dart';
import 'package:mid/mid.dart';

part 'item.g.dart';

@JsonSerializable()
class Item {
  @Renamed()
  int? own;
}
''');
    }
    workspace.write('mid/lib/mid.dart', "export 'package:core/core.dart';\n");
    final worker = await workspace.startWorker();
    addTearDown(worker.close);

    for (final (name, targets) in [
      ('one', ['model']),
      ('two', ['model', 'other']),
      ('one', ['other', 'model']),
      ('three', ['other', 'model']),
    ]) {
      workspace.write('core/lib/core.dart', core(name));
      for (final target in targets) {
        final fresh = workspace.buildWithoutWorker(target);
        expect(fresh.exitCode, 0, reason: fresh.log);
        expect(fresh.generated, contains("json['$name']"));
        await check(worker, target, fresh, '"$name" for $target');
      }
    }
  });

  test('a fixed random sequence of changes', () async {
    final random = _Random(_seed);
    String field(String prefix) => '$prefix${random.below(3)}';
    void toggle(String path, String text) => workspace.files.containsKey(path)
        ? workspace.remove(path)
        : workspace.write(path, text);
    final changes = <void Function()>[
      for (final target in _targets)
        () => workspace.write(
          '$target/lib/item.dart',
          _item(random.of(['extra', 'mid', 'core', 'helper'])),
        ),
      for (final target in _targets)
        () => toggle('$target/lib/helper.dart', _helper(field('h'))),
      () => workspace.write('extra/lib/extra.dart', _extra(field('e'))),
      () => workspace.write(
        'mid/lib/mid.dart',
        _mid(random.of(['extra', 'core']), field('m')),
      ),
      () => workspace.write('core/lib/core.dart', _core(field('c'))),
      () => toggle('core/lib/core.dart', _core(field('c'))),
      () => toggle('extra/lib/extra.dart', _extra(field('e'))),
    ];
    for (final target in _targets) {
      workspace.write('$target/lib/item.dart', _item('extra'));
    }
    workspace
      ..write('extra/lib/extra.dart', _extra('e0'))
      ..write('mid/lib/mid.dart', _mid('core', 'm0'))
      ..write('core/lib/core.dart', _core('c0'));
    final worker = await workspace.startWorker();
    addTearDown(worker.close);

    final known = <String, Answer>{};
    for (var step = 0; step < _steps; step++) {
      for (var n = 1 + random.below(2); n > 0; n--) {
        random.of(changes)();
      }
      final target = random.of(_targets);
      final files = workspace.files.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      final fresh = known['$target $files'] ??= workspace.buildWithoutWorker(
        target,
      );
      await check(worker, target, fresh, 'step $step of $target: $files');
    }
  });
}

const _targets = ['model', 'other', 'third', 'fourth', 'narrow'];
const _seed = 4;
const _steps = 30;

/// The same numbers in every Dart version, unlike `Random(seed)`.
class _Random {
  _Random(this._state);

  int _state;

  int below(int limit) {
    _state = (_state * 1103515245 + 12345) & 0x7fffffff;
    return (_state >> 16) % limit;
  }

  T of<T>(List<T> values) => values[below(values.length)];
}

String _item(String base) =>
    '''
import 'package:json_annotation/json_annotation.dart';
import '${base == 'helper' ? 'helper.dart' : 'package:$base/$base.dart'}';

part 'item.g.dart';

@JsonSerializable()
class Item extends ${base[0].toUpperCase()}${base.substring(1)} {
  Item();
  int? own;
}
''';

String _pubspec(String name, List<String> dependencies) =>
    '''
name: $name
environment:
  sdk: ^3.13.0
dependencies:
${[for (final name in dependencies) '  $name: any\n'].join()}''';

String _options(bool includeIfNull) =>
    '''
targets:
  \$default:
    builders:
      json_serializable:
        options:
          include_if_null: $includeIfNull
''';

String _helper(String field) => 'class Helper { int? $field; }\n';
String _extra(String field) => 'class Extra { int? $field; }\n';
String _core(String field) => 'class Core { int? $field; }\n';
String _mid(String base, String field) =>
    '''
import 'package:$base/$base.dart';

class Mid extends ${base == 'core' ? 'Core' : 'Extra'} { int? $field; }
''';
