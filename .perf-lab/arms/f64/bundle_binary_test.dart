/// Unit tests for `bundle_binary.dart`.
library;

import 'dart:io';

import 'package:test/test.dart';

import 'bundle_binary.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('bundle_binary_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  File writeInput(String rel, String content) {
    final file = File('${tmp.path}/in/$rel')
      ..parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    return file;
  }

  test('bundles exe without native dir and skips empty lib/share', () {
    final File exe = writeInput('server', 'exe-bytes');
    final outDir = '${tmp.path}/out_plain';

    writeBinaryBundle(<String>[
      '--out',
      outDir,
      '--bin',
      exe.path,
      'server',
    ], isMacOsOverride: false);

    expect(File('$outDir/bin/server').readAsStringSync(), 'exe-bytes');
    expect(Directory('$outDir/lib').existsSync(), isFalse);
    expect(Directory('$outDir/share').existsSync(), isFalse);
    if (!Platform.isWindows) {
      final int mode = File('$outDir/bin/server').statSync().mode;
      expect(mode & 0x49, isNonZero);
    }
  });

  test('copies the file behind a link in data', () {
    final File exe = writeInput('server', 'exe-bytes');
    final File data = writeInput('data.txt', 'data');
    final link = Link('${tmp.path}/in/link.txt')..createSync(data.path);
    final outDir = '${tmp.path}/out_link';

    writeBinaryBundle(<String>[
      '--out',
      outDir,
      '--bin',
      exe.path,
      'server',
      '--data',
      link.path,
      'link.txt',
    ], isMacOsOverride: false);

    final copy = '$outDir/share/link.txt';
    expect(FileSystemEntity.isLinkSync(copy), isFalse);
    expect(File(copy).readAsStringSync(), 'data');
  });

  test('copies runtime files beside dartaotruntime.exe in bin/', () {
    final File aot = writeInput('app.aot', 'aot-bytes');
    final File runtime = writeInput('sdk/bin/dartaotruntime.exe', 'rt-bytes');
    final File dll = writeInput('sdk/bin/loader.dll', 'dll-bytes');
    final outDir = '${tmp.path}/out_win';

    writeBinaryBundle(<String>[
      '--out',
      outDir,
      '--bin',
      aot.path,
      'app.aot',
      '--runtime',
      runtime.path,
      'dartaotruntime.exe',
      '--runtime-file',
      dll.path,
      'loader.dll',
    ], isMacOsOverride: false);

    expect(
      File('$outDir/bin/dartaotruntime.exe').readAsStringSync(),
      'rt-bytes',
    );
    expect(File('$outDir/bin/loader.dll').readAsStringSync(), 'dll-bytes');
    expect(Directory('$outDir/lib').existsSync(), isFalse);
  });

  test('bundles aot-snapshot with runtime, native libs, and share data', () {
    final File aot = writeInput('app.aot', 'aot-bytes');
    final File runtime = writeInput('dartaotruntime', 'rt-bytes');
    final File libA = writeInput('native/lib/libfoo.so', 'so-bytes');
    final File data = writeInput('assets/cfg.json', '{"ok":true}');
    final outDir = '${tmp.path}/out_full';

    writeBinaryBundle(<String>[
      '--out',
      outDir,
      '--bin',
      aot.path,
      'app.aot',
      '--runtime',
      runtime.path,
      'dartaotruntime',
      '--native-dir',
      libA.parent.parent.path,
      '--data',
      data.path,
      'pkg/assets/cfg.json',
    ], isMacOsOverride: false);

    expect(File('$outDir/bin/app.aot').readAsStringSync(), 'aot-bytes');
    expect(File('$outDir/bin/dartaotruntime').readAsStringSync(), 'rt-bytes');
    expect(File('$outDir/lib/libfoo.so').readAsStringSync(), 'so-bytes');
    expect(
      File('$outDir/share/pkg/assets/cfg.json').readAsStringSync(),
      '{"ok":true}',
    );
  });

  test('does not create lib/ when native dir has no files under lib/', () {
    final File exe = writeInput('server', 'exe-bytes');
    final emptyNative = Directory('${tmp.path}/empty_native')..createSync();
    final outDir = '${tmp.path}/out_empty_native';

    writeBinaryBundle(<String>[
      '--out',
      outDir,
      '--bin',
      exe.path,
      'server',
      '--native-dir',
      emptyNative.path,
    ], isMacOsOverride: false);

    expect(File('$outDir/bin/server').existsSync(), isTrue);
    expect(Directory('$outDir/lib').existsSync(), isFalse);
  });

  test('rejects conflicting data paths and invalid arguments', () {
    final File exe = writeInput('server', 'exe-bytes');
    final File d1 = writeInput('a/cfg.txt', 'one');
    final File d2 = writeInput('b/cfg.txt', 'two-longer');
    final outDir = '${tmp.path}/out_conflict';

    expect(
      () => writeBinaryBundle(<String>[
        '--out',
        outDir,
        '--bin',
        exe.path,
        'server',
        '--data',
        d1.path,
        'cfg.txt',
        '--data',
        d2.path,
        'cfg.txt',
      ], isMacOsOverride: false),
      throwsA(
        isA<BundleError>().having(
          (BundleError e) => e.message,
          'message',
          contains('Two data files share bundle path share/cfg.txt'),
        ),
      ),
    );

    expect(
      () => parseBundleRequest(<String>['--unknown']),
      throwsA(isA<BundleError>()),
    );
    expect(
      () => parseBundleRequest(<String>['--out', '/tmp/x']),
      throwsA(isA<BundleError>()),
    );
  });
}
