// Closed outlines: which modules a request reads, and which a compile carries.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'module_closure.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('module_closure_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String module(String dir, Map<String, Object?> index) {
    Directory(dir).createSync(recursive: true);
    File('$dir/index.json').writeAsStringSync(jsonEncode(index));
    File('$dir/outline.dill').writeAsStringSync('dill $dir');
    return dir;
  }

  test('a directory that carries nothing is read as it is', () {
    final String a = module('${tmp.path}/a', {'outline': 'outline.dill'});
    final InputModules modules = expandInputModules([a]);
    expect(modules.dirs, [a]);
    expect(modules.carriersOf((_) => true), isEmpty);
  });

  test('carried modules follow the declared ones, once each', () {
    final String a = module('${tmp.path}/a', {
      'outline': 'outline.dill',
      'id': 'aa',
      'closure': ['cc', 'dd'],
    });
    final String b = module('${tmp.path}/b', {
      'outline': 'outline.dill',
      'id': 'bb',
      'closure': ['dd', 'aa'],
    });
    final InputModules modules = expandInputModules([a, b]);
    expect(modules.dirs, [a, b, '$a/closure/cc', '$a/closure/dd']);
    expect(modules.carrier['$a/closure/dd'], a);
    expect(modules.ids['$a/closure/cc'], 'cc');
    expect(modules.carriersOf((String dir) => dir == '$a/closure/cc'), {a});
    expect(modules.carriersOf((String dir) => dir == '$a/closure/dd'), {a});
    expect(modules.carriersOf((String dir) => dir == b), isEmpty);
  });

  group('carriersOf', () {
    test('is empty for an empty closure', () {
      final InputModules empty = expandInputModules(const []);
      expect(empty.dirs, isEmpty);
      expect(empty.carriersOf((_) => true), isEmpty);
    });

    test('does not treat a declared directory as carrying itself', () {
      final String a = module('${tmp.path}/a', {
        'outline': 'outline.dill',
        'id': 'aa',
        'closure': ['cc'],
      });
      final String b = module('${tmp.path}/b', {
        'outline': 'outline.dill',
        'id': 'bb',
      });
      final InputModules modules = expandInputModules([a, b]);
      expect(modules.carriersOf((String dir) => dir == a || dir == b), isEmpty);
    });

    test('finds the root carrier of a transitive closure chain', () {
      final String leaf = module('${tmp.path}/leaf', {
        'outline': 'outline.dill',
        'id': 'leaf_id',
      });
      final String mid = module('${tmp.path}/mid', {
        'outline': 'outline.dill',
        'id': 'mid_id',
        'closure': ['leaf_id'],
      });
      final String high = module('${tmp.path}/high', {
        'outline': 'outline.dill',
        'id': 'high_id',
        'closure': ['mid_id', 'leaf_id'],
      });
      expect(expandInputModules([mid]).dirs, [mid, '$mid/closure/leaf_id']);
      expect(expandInputModules([leaf]).carriersOf((_) => true), isEmpty);
      final InputModules modules = expandInputModules([high]);
      expect(
        modules.carriersOf((String dir) => dir == '$high/closure/leaf_id'),
        {high},
      );
      expect(modules.carriersOf((String dir) => dir == high), isEmpty);
    });

    test('returns only declared directories carrying at least one matching '
        'module across multiple carriers', () {
      final String a = module('${tmp.path}/a', {
        'outline': 'outline.dill',
        'id': 'aa',
        'closure': ['c1', 'c2'],
      });
      final String b = module('${tmp.path}/b', {
        'outline': 'outline.dill',
        'id': 'bb',
        // `c2` is already carried by `a`; `c3` will not match.
        'closure': ['c2', 'c3'],
      });
      final String c = module('${tmp.path}/c', {
        'outline': 'outline.dill',
        'id': 'cc',
        'closure': ['c4', 'c5'],
      });
      final String d = module('${tmp.path}/d', {
        'outline': 'outline.dill',
        'id': 'dd',
      });
      final InputModules modules = expandInputModules([a, b, c, d]);
      final needed = {
        // Direct own module `d` is needed, plus `c1` (under `a`), `c2`
        // (under `a`, not `b`), `c4` and `c5` (both under `c`).
        d,
        '$a/closure/c1',
        '$a/closure/c2',
        '$c/closure/c4',
        '$c/closure/c5',
      };
      expect(modules.carriersOf(needed.contains), {a, c});
    });
  });

  group('the modules an outline reaches', () {
    final moduleOf = {'x': 'X', 'y': 'Y', 'z': 'Z'};
    bool ignored(String l) => l == 'self' || l.startsWith('dart:');

    test('are those it names, and those they name', () {
      expect(
        reachedModules(
          named: {'x', 'dart:core', 'self'},
          moduleOf: moduleOf,
          refsOf: {
            'X': {'y'},
            'Y': <String>{},
            'Z': <String>{},
          },
          all: ['X', 'Y', 'Z'],
          ignored: ignored,
        ),
        ['X', 'Y'],
      );
    });

    test('are none when it names none', () {
      expect(
        reachedModules(
          named: <String>{},
          moduleOf: moduleOf,
          refsOf: {'X': <String>{}},
          all: ['X', 'Y', 'Z'],
          ignored: ignored,
        ),
        isEmpty,
      );
    });

    test('are all of them when a reached module records no refs', () {
      expect(
        reachedModules(
          named: {'x'},
          moduleOf: moduleOf,
          refsOf: {'X': null},
          all: ['X', 'Y', 'Z'],
          ignored: ignored,
        ),
        ['X', 'Y', 'Z'],
      );
    });

    test('are all of them when a library belongs to no module', () {
      expect(
        reachedModules(
          named: {'x', 'lost'},
          moduleOf: moduleOf,
          refsOf: {'X': <String>{}},
          all: ['X', 'Y', 'Z'],
          ignored: ignored,
        ),
        ['X', 'Y', 'Z'],
      );
    });
  });
}
