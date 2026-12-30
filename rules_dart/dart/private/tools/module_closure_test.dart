// Closed outlines: which modules a request reads, and which a compile carries.

import 'dart:collection';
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

  group('a short name of a closure file', () {
    const st = '-ST-0123456789ab';
    String dir(String config, int i) =>
        'bazel-out/$config/bin/pkg/m$i.koutline';
    _Inputs inputs(Iterable<String> dirs) => _Inputs({
      for (final dir in dirs) ...['$dir/index.json', '$dir/outline.dill'],
    });
    List<String> resolve(
      Iterable<String> names, {
      required List<String> roots,
      required _Inputs declared,
    }) {
      final closure = ClosureNames(roots, declared: declared);
      return [for (final name in names) ...closure.directoriesOf(name)];
    }

    test('reads the inputs once for a closure that no root fits', () {
      // An entry with defines: its root is its own folder, all that it depends
      // on lies in another.
      final List<String> dirs = [
        for (var i = 0; i < 1000; i++) dir('k8-fastbuild$st', i),
      ];
      final _Inputs declared = inputs(dirs);
      expect(
        resolve(
          [for (var i = 0; i < 1000; i++) '=$st|bin|pkg/m$i.koutline'],
          roots: ['bazel-out/k8-fastbuild/bin'],
          declared: declared,
        ),
        dirs,
      );
      expect(declared.reads, 1);
    });

    test('is what the request declares, wherever that lies', () {
      final String old = dir('k8-fastbuild', 0);
      final String now = dir('k8-opt', 0);
      List<String> of(
        List<String> configs,
        List<String> declared, [
        int times = 1,
      ]) => resolve(
        List.filled(times, '=|bin|pkg/m0.koutline'),
        roots: [for (final c in configs) 'bazel-out/$c/bin'],
        declared: inputs(declared),
      );
      expect(of(['k8-fastbuild', 'k8-opt'], [now]), [now]);
      expect(of(['k8-fastbuild'], [now]), [now]);
      expect(of(['k8-fastbuild', 'k8-fastbuild'], [old]), [old]);
      // One library in two modes: both, once.
      expect(of(['k8-dbg'], [old, now]), [old, now]);
      expect(of(['k8-fastbuild', 'k8-opt'], [old, now], 2), [old, now]);
      // No input has it: a path that the compiler then refuses to read.
      expect(of(['k8-fastbuild'], [dir('k8-opt', 1)]), [old]);
      // Mapped paths, which the request does not list.
      expect(of(['cfg'], [old]), [dir('cfg', 0)]);
      // A process of its own knows no inputs, and guesses nothing.
      expect(of(['k8-fastbuild'], []), [old]);
      final Matcher two = throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('names more than one module'),
        ),
      );
      expect(() => of(['k8-fastbuild', 'k8-opt'], []), two);
      expect(() => of(['k8-fastbuild'], [], 2), two);
    });

    test('twins are the same module in another output root', () {
      final List<String> a = [
        dir('k8-opt', 0),
        dir('k8-opt', 1),
        dir('k8-fastbuild', 1),
      ];
      expect(twinModules(a), {a[2]: a[1]});
      expect(twinModules(a.take(2)), isEmpty);
      // A build setting transition (`-ST-<hash>`) or any other output root
      // still identifies the same module by its path below the root.
      expect(twinModules([dir('k8-opt', 0), dir('k8-opt$st', 0)]), {
        dir('k8-opt$st', 0): dir('k8-opt', 0),
      });
      expect(twinModules([dir('k8-opt', 0), dir('arm64-dbg', 0)]), {
        dir('arm64-dbg', 0): dir('k8-opt', 0),
      });
      expect(
        twinModules([
          'bazel-out/k8-opt/bin/external/r+/pkg/m0.koutline',
          'bazel-out/k8-opt$st/bin/external/r+/pkg/m0.koutline',
        ]),
        {
          'bazel-out/k8-opt$st/bin/external/r+/pkg/m0.koutline':
              'bazel-out/k8-opt/bin/external/r+/pkg/m0.koutline',
        },
      );
      expect(
        twinModules([
          r'bazel-out\k8-opt\bin\pkg\m0.koutline',
          r'bazel-out\k8-opt-ST-123\bin\pkg\m0.koutline',
        ]),
        {
          r'bazel-out\k8-opt-ST-123\bin\pkg\m0.koutline':
              r'bazel-out\k8-opt\bin\pkg\m0.koutline',
        },
      );
      // Different output kinds (bin vs genfiles) are not twins.
      expect(
        twinModules([
          'bazel-out/k8-opt/bin/pkg/m0.koutline',
          'bazel-out/k8-opt/genfiles/pkg/m0.koutline',
        ]),
        isEmpty,
      );
      // Different libraries in different roots are not twins.
      expect(twinModules([dir('k8-opt', 0), dir('k8-opt$st', 1)]), isEmpty);
      // The same path twice is not a twin.
      expect(twinModules([dir('k8-opt', 0), dir('k8-opt', 0)]), isEmpty);
      expect(twinModules(['a/b', 'a/b']), isEmpty);
    });

    test('formats two-builds errors with library, folders, and cquery', () {
      const first = 'bazel-out/k8-fastbuild/bin/modes/setting_two/two.koutline';
      const second =
          'bazel-out/k8-fastbuild-ST-abc/bin/modes/setting_two/two.koutline';
      final String msg = formatTwoBuildsError(
        label: '@@//modes:print_two',
        output: 'bazel-out/k8-fastbuild/bin/modes/print_two.entry.kmod',
        firstDir: first,
        secondDir: second,
        flutter: false,
      );
      expect(msg, contains('//modes:print_two: its dependencies hold'));
      expect(msg, contains('two different builds of one library'));
      expect(msg, contains('  //modes/setting_two:two'));
      expect(msg, contains('    $first'));
      expect(msg, contains('    $second'));
      expect(
        msg,
        contains(
          'bazel cquery --noimplicit_deps '
          '"allpaths(//modes:print_two, '
          "filter('//:?modes.setting_two.two\$', deps(//modes:print_two)))\"",
        ),
      );
      expect(msg, isNot(contains('Asked to load several summaries')));

      // Without a target label, prints the output path and no guessed cquery.
      const entryOut =
          'bazel-out/k8-fastbuild/bin/modes/sub/app_test.flutter_entry.kmod';
      final String noLabelMsg = formatTwoBuildsError(
        label: '',
        output: entryOut,
        firstDir: 'bazel-out/k8-fastbuild/bin/modes/lib.app_debug.tracked.flutter.koutline',
        secondDir: 'bazel-out/k8-fastbuild-ST-abc/bin/modes/lib.app_debug.tracked.flutter.koutline',
        flutter: true,
      );
      expect(noLabelMsg, contains('$entryOut: its dependencies hold'));
      expect(noLabelMsg, contains('  //modes:lib'));
      expect(noLabelMsg, isNot(contains('bazel cquery')));

      // Under `_test_vm`, the label is ambiguous: prints the folders and no
      // guessed label or cquery line.
      for (final rel in [
        'pkg/_test_vm/a',
        '_test_vm/a',
        'pkg/_test_vm/sub/a',
      ]) {
        final a = 'bazel-out/k8-fastbuild/bin/$rel.koutline';
        final b = 'bazel-out/k8-fastbuild-ST-abc/bin/$rel.koutline';
        expect(moduleLocationOf(a, flutter: false), isNull, reason: rel);
        final String vmMsg = formatTwoBuildsError(
          label: '//app:app',
          output: 'bazel-out/k8-fastbuild/bin/app/app.entry.kmod',
          firstDir: a,
          secondDir: b,
          flutter: false,
        );
        expect(vmMsg, contains('    $a'), reason: rel);
        expect(vmMsg, contains('    $b'), reason: rel);
        expect(vmMsg, isNot(contains('bazel cquery')), reason: rel);
      }
    });
  });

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

/// The inputs of a request, which count how often all of them are read.
class _Inputs extends MapBase<String, Object?> {
  _Inputs(this._paths);

  final Set<String> _paths;
  int reads = 0;

  @override
  Iterable<String> get keys {
    reads++;
    return _paths;
  }

  @override
  bool get isEmpty => _paths.isEmpty;
  @override
  bool get isNotEmpty => _paths.isNotEmpty;
  @override
  bool containsKey(Object? key) => _paths.contains(key);
  @override
  Object? operator [](Object? key) => null;
  @override
  void operator []=(String key, Object? value) => throw UnsupportedError('');
  @override
  Object? remove(Object? key) => throw UnsupportedError('');
  @override
  void clear() => throw UnsupportedError('');
}
