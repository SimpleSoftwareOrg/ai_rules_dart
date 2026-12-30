// Unit tests for twin_build_check: byte-for-byte comparison of two builds.
import 'dart:io';

import 'package:test/test.dart';

import '../twin_build_check.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('twin_build_check_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String writeTree(String name, Map<String, List<int>> files) {
    final dir = '${tmp.path}/$name';
    for (final MapEntry(:key, :value) in files.entries) {
      File('$dir/$key')
        ..createSync(recursive: true)
        ..writeAsBytesSync(value);
    }
    return dir;
  }

  int run({
    required String firstOutline,
    required String secondOutline,
    required String firstKmod,
    required String secondKmod,
    required String stamp,
    required StringBuffer err,
    String message = 'two builds message',
  }) => runTwinBuildCheck([
    '--first-outline',
    firstOutline,
    '--second-outline',
    secondOutline,
    '--first-kmod',
    firstKmod,
    '--second-kmod',
    secondKmod,
    '--stamp',
    stamp,
    '--message',
    message,
  ], err);

  test('passes and writes a deterministic stamp for equal trees', () {
    final String o1 = writeTree('dir with spaces/a.koutline', {
      'index.json': [1, 2, 3],
      'sub/outline.dill': [4, 5],
    });
    final String o2 = writeTree('dir with spaces/b.koutline', {
      'index.json': [1, 2, 3],
      'sub/outline.dill': [4, 5],
    });
    final String k1 = writeTree('a.kmod', {
      '0.dill': [9, 8, 7],
    });
    final String k2 = writeTree('b.kmod', {
      '0.dill': [9, 8, 7],
    });
    final stamp = '${tmp.path}/out.ok';
    final err = StringBuffer();
    expect(
      run(
        firstOutline: o1,
        secondOutline: o2,
        firstKmod: k1,
        secondKmod: k2,
        stamp: stamp,
        err: err,
      ),
      0,
    );
    expect(err.toString(), isEmpty);
    expect(File(stamp).readAsStringSync(), 'ok\n');
  });

  test('fails on differing outline bytes', () {
    final String o1 = writeTree('a.koutline', {
      'outline.dill': [1, 2],
    });
    final String o2 = writeTree('b.koutline', {
      'outline.dill': [1, 3],
    });
    final String k1 = writeTree('a.kmod', {
      '0.dill': [9],
    });
    final String k2 = writeTree('b.kmod', {
      '0.dill': [9],
    });
    final stamp = '${tmp.path}/out.ok';
    final err = StringBuffer();
    expect(
      run(
        firstOutline: o1,
        secondOutline: o2,
        firstKmod: k1,
        secondKmod: k2,
        stamp: stamp,
        err: err,
      ),
      1,
    );
    expect(err.toString(), contains('two builds message'));
    expect(err.toString(), contains('different bytes: outline.dill'));
    expect(File(stamp).existsSync(), isFalse);
  });

  test('fails on differing kmod bytes even when outlines match', () {
    final String o1 = writeTree('a.koutline', {
      'outline.dill': [1, 2],
    });
    final String o2 = writeTree('b.koutline', {
      'outline.dill': [1, 2],
    });
    final String k1 = writeTree('a.kmod', {
      '0.dill': [9, 1],
    });
    final String k2 = writeTree('b.kmod', {
      '0.dill': [9, 2],
    });
    final err = StringBuffer();
    expect(
      run(
        firstOutline: o1,
        secondOutline: o2,
        firstKmod: k1,
        secondKmod: k2,
        stamp: '${tmp.path}/out.ok',
        err: err,
      ),
      1,
    );
    expect(err.toString(), contains('different bytes: 0.dill'));
  });

  test('fails on missing file, extra file, or missing directory', () {
    final String o1 = writeTree('a.koutline', {
      'a': [1],
    });
    final String o2 = writeTree('b.koutline', {
      'a': [1],
      'b': [2],
    });
    final String k1 = writeTree('a.kmod', {
      '0.dill': [1],
    });
    final String k2 = writeTree('b.kmod', {
      '0.dill': [1],
    });
    final err1 = StringBuffer();
    expect(
      run(
        firstOutline: o1,
        secondOutline: o2,
        firstKmod: k1,
        secondKmod: k2,
        stamp: '${tmp.path}/out1.ok',
        err: err1,
      ),
      1,
    );
    expect(err1.toString(), contains('missing b'));

    final err2 = StringBuffer();
    expect(
      run(
        firstOutline: o1,
        secondOutline: '${tmp.path}/nope',
        firstKmod: k1,
        secondKmod: k2,
        stamp: '${tmp.path}/out2.ok',
        err: err2,
      ),
      1,
    );
    expect(err2.toString(), contains('cannot read'));
  });

  test('follows symlinked directory and files like a Bazel sandbox', () {
    final String raw1 = writeTree('raw1.koutline', {
      'outline.dill': [1, 2, 3],
    });
    final String raw2 = writeTree('raw2.koutline', {
      'outline.dill': [1, 2, 3],
    });
    final linkedDir = '${tmp.path}/linked1.koutline';
    Link(linkedDir).createSync(raw1);
    final fileDir = '${tmp.path}/linked2.koutline';
    Directory(fileDir).createSync();
    Link('$fileDir/outline.dill').createSync('$raw2/outline.dill');
    final String k1 = writeTree('sym_a.kmod', {
      '0.dill': [9],
    });
    final String k2 = writeTree('sym_b.kmod', {
      '0.dill': [9],
    });
    final stamp = '${tmp.path}/sym.ok';
    final err = StringBuffer();
    expect(
      run(
        firstOutline: linkedDir,
        secondOutline: fileDir,
        firstKmod: k1,
        secondKmod: k2,
        stamp: stamp,
        err: err,
      ),
      0,
    );
    expect(err.toString(), isEmpty);
    expect(File(stamp).readAsStringSync(), 'ok\n');
  });
}
