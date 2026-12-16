// The file operations of a flavour's fix-up (`module_env.dart`): the copy of
// the shared compile's outputs runs again over what a failed attempt wrote,
// and the paths it lists and copies stay readable past Windows' `MAX_PATH`.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'module_env.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('module_env_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String path, String text) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  /// A shared compile's outputs, its digests nested as deep as a package's
  /// directories.
  FixupOf shared() {
    final root = '${tmp.path}/shared';
    write('$root/m.kmod/0.dill', 'module');
    write('$root/m.kmod/1.dill', 'module part');
    Directory('$root/m.kmod/empty').createSync(recursive: true);
    write('$root/m.koutline/0.dill', 'outline');
    write('$root/m.excluded', 'left out');
    write('$root/m.klib/lib/src/geometry/generators/a.digest', 'a');
    write('$root/m.klib/libraries', 'list');
    return (
      kmod: '$root/m.kmod',
      outline: '$root/m.koutline',
      excluded: '$root/m.excluded',
      unused: '$root/m.unused',
      envRecord: '$root/m.env',
      digests: '$root/m.klib',
    );
  }

  test('the copy of the shared outputs runs again over a failed attempt', () {
    final FixupOf of = shared();
    final out = '${tmp.path}/flavour';
    void copy() => copyShared(
      of,
      kmod: '$out/m.kmod',
      outline: '$out/m.koutline',
      excluded: '$out/m.excluded',
      digests: '$out/m.klib',
    );

    copy();
    // A retry finds the first attempt's files, one of them left otherwise.
    File('$out/m.kmod/0.dill').writeAsStringSync('half written');
    copy();

    expect(File('$out/m.kmod/0.dill').readAsStringSync(), 'module');
    expect(File('$out/m.kmod/1.dill').readAsStringSync(), 'module part');
    expect(Directory('$out/m.kmod/empty').existsSync(), isTrue);
    expect(File('$out/m.koutline/0.dill').readAsStringSync(), 'outline');
    expect(File('$out/m.excluded').readAsStringSync(), 'left out');
    expect(digestFiles('$out/m.klib'), [
      'lib/src/geometry/generators/a.digest',
      'libraries',
    ]);
    expect(
      sameAsShared(
        of,
        kmod: '$out/m.kmod',
        outline: '$out/m.koutline',
        excluded: '$out/m.excluded',
        digests: '$out/m.klib',
      ),
      isTrue,
    );
  });

  test('copyShared and sameAsShared handle version 2 bundled k*.bin and index.json', () {
    final root = '${tmp.path}/shared_v2';
    write('$root/m.kmod/k0.bin', 'bundle0');
    write('$root/m.kmod/k1.bin', 'bundle1');
    write(
      '$root/m.kmod/index.json',
      jsonEncode({
        'version': 2,
        'sccs': [
          {
            'dill': '0.dill',
            'defines': ['m/lib/a.dart'],
            'imports': <String>[],
            'bundle': 'k0.bin',
            'offset': 0,
            'length': 7,
          },
          {
            'dill': '1.dill',
            'defines': ['m/lib/b.dart'],
            'imports': ['m/lib/a.dart'],
            'bundle': 'k1.bin',
            'offset': 0,
            'length': 7,
          },
        ],
      }),
    );
    write('$root/m.koutline/outline.dill', 'outline');
    write('$root/m.koutline/index.json', '{"version": 2}');
    write('$root/m.excluded', '');
    write('$root/m.klib/lib/a.dart.digest', 'digest-a');
    write('$root/m.klib/.libraries', 'm/lib/a.dart\n');
    final FixupOf of = (
      kmod: '$root/m.kmod',
      outline: '$root/m.koutline',
      excluded: '$root/m.excluded',
      unused: '$root/m.unused',
      envRecord: '$root/m.env',
      digests: '$root/m.klib',
    );
    final out = '${tmp.path}/flavour_v2';
    void copy() => copyShared(
      of,
      kmod: '$out/m.kmod',
      outline: '$out/m.koutline',
      excluded: '$out/m.excluded',
      digests: '$out/m.klib',
    );

    copy();
    File('$out/m.kmod/k0.bin').writeAsStringSync('corrupted');
    expect(
      sameAsShared(
        of,
        kmod: '$out/m.kmod',
        outline: '$out/m.koutline',
        excluded: '$out/m.excluded',
        digests: '$out/m.klib',
      ),
      isFalse,
    );

    copy();
    expect(File('$out/m.kmod/k0.bin').readAsStringSync(), 'bundle0');
    expect(File('$out/m.kmod/k1.bin').readAsStringSync(), 'bundle1');
    final decoded = jsonDecode(
      File('$out/m.kmod/index.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(decoded['version'], 2);
    expect(
      sameAsShared(
        of,
        kmod: '$out/m.kmod',
        outline: '$out/m.koutline',
        excluded: '$out/m.excluded',
        digests: '$out/m.klib',
      ),
      isTrue,
    );
  });

  test('copyFileReplacing replaces a file and makes its directory', () {
    write('${tmp.path}/from', 'new');
    write('${tmp.path}/to/x', 'old');
    copyFileReplacing('${tmp.path}/from', '${tmp.path}/to/x');
    copyFileReplacing('${tmp.path}/from', '${tmp.path}/deep/er/y');
    expect(File('${tmp.path}/to/x').readAsStringSync(), 'new');
    expect(File('${tmp.path}/deep/er/y').readAsStringSync(), 'new');
  });

  test('digestFiles lists files only, relative, with / and sorted', () {
    write('${tmp.path}/d/b/c.digest', '');
    write('${tmp.path}/d/a', '');
    Directory('${tmp.path}/d/empty').createSync();
    expect(digestFiles('${tmp.path}/d'), ['a', 'b/c.digest']);
  });

  group('windowsLongPath', () {
    const cwd = r'C:\b\abc\execroot\_main';

    test(r'makes a relative path absolute, behind \\?\', () {
      expect(
        windowsLongPath('bazel-out/x/bin/m.klib/lib', cwd: cwd),
        r'\\?\C:\b\abc\execroot\_main\bazel-out\x\bin\m.klib\lib',
      );
    });

    test('resolves . and .. and repeated separators', () {
      expect(
        windowsLongPath(r'bazel-out\.\x\\..\y', cwd: cwd),
        r'\\?\C:\b\abc\execroot\_main\bazel-out\y',
      );
      expect(windowsLongPath(r'C:\..\..', cwd: cwd), r'\\?\C:\');
    });

    test('keeps a drive path, a share and an extended path', () {
      expect(windowsLongPath('D:/a/b', cwd: cwd), r'\\?\D:\a\b');
      expect(
        windowsLongPath(r'\\server\share\a\..\..\..', cwd: cwd),
        r'\\?\UNC\server\share',
      );
      expect(windowsLongPath(r'\\?\D:\a', cwd: cwd), r'\\?\D:\a');
    });

    test('a rooted path takes the drive of cwd', () {
      expect(windowsLongPath(r'\x\y', cwd: cwd), r'\\?\C:\x\y');
    });

    test('a path past 260 characters keeps every part', () {
      final String deep = List.filled(30, 'directory').join('/');
      final String long = windowsLongPath(deep, cwd: cwd);
      expect(long.length, greaterThan(260));
      expect(long.split(r'\').where((p) => p == 'directory'), hasLength(30));
    });
  });

  group('RecordingDefines and envKeysError', () {
    test('tracks codeRead separately from target record() calls', () {
      final defines = RecordingDefines({'A': '1', 'dart.vm.product': 'true'});
      defines.exempt.add('dart.vm.product');
      defines.armed = true;

      expect(defines['A'], '1');
      expect(defines.containsKey('B'), isFalse);
      // Lowering calls record('dart.vm.product') directly without indexing.
      expect(defines['dart.vm.product'], 'true');
      defines.record('dart.vm.product');

      expect(defines.codeRead, {'A', 'B'});
      expect(defines.read, {'A': '1', 'B': null, 'dart.vm.product': 'true'});
    });

    test(
      'envKeysError allows codeRead subset and ignores record-only keys',
      () {
        final reads = EnvReads()
          ..read.addAll({'A': '1', 'dart.vm.product': 'true'})
          ..codeRead.add('A');
        expect(envKeysError(reads, {'A'}, targetLabel: '//pkg:lib'), isNull);
      },
    );

    test('envKeysError reports undeclared keys and whole-map reads', () {
      final missing = EnvReads()
        ..read.addAll({'B': null, 'C': null})
        ..codeRead.addAll({'C', 'B'});
      final String? err = envKeysError(missing, {
        'A',
      }, targetLabel: '//pkg:lib');
      expect(
        err,
        "module_compiler: //pkg:lib: module read undeclared Dart environment key(s) 'B', 'C' "
        '(declared env_keys: [A]); add them to env_keys or set env_keys = ["*"].',
      );

      final allReads = EnvReads()..all = true;
      expect(
        envKeysError(allReads, {'A'}, targetLabel: '//pkg:lib'),
        'module_compiler: //pkg:lib: compiled module read the whole Dart environment, '
        'but env_keys restricts it to [A]; set env_keys = ["*"].',
      );
    });
  });
}
