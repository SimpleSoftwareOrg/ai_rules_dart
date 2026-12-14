// A worker that keeps the build state of a target writes what a run without a
// worker writes, after any order of edits, added files and removed files.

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

const _targets = ['model', 'other'];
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

String _helper(String field) => 'class Helper { int? $field; }\n';
String _extra(String field) => 'class Extra { int? $field; }\n';
String _core(String field) => 'class Core { int? $field; }\n';
String _mid(String base, String field) =>
    '''
import 'package:$base/$base.dart';

class Mid extends ${base == 'core' ? 'Core' : 'Extra'} { int? $field; }
''';
