import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'copy_executable.dart';

void main(List<String> args) {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('copy_exe_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('copies a regular file with executable mode', () {
    final src = File('${tmp.path}/src.bin')
      ..writeAsBytesSync(<int>[1, 2, 3, 4, 5]);
    final dstPath = '${tmp.path}/nested/dst.bin';

    expect(copyExecutableFile(src.path, dstPath), isNull);

    final dst = File(dstPath);
    expect(dst.existsSync(), isTrue);
    expect(
      FileSystemEntity.typeSync(dstPath, followLinks: false),
      FileSystemEntityType.file,
    );
    expect(dst.readAsBytesSync(), <int>[1, 2, 3, 4, 5]);
    if (!Platform.isWindows) {
      final int mode = dst.statSync().mode & 0x1ff;
      expect(mode & 0x49, 0x49, reason: 'executable bits must be set');
    }
  });

  test('follows a symlink source so the copy is a real file', () {
    final target = File('${tmp.path}/real.bin')..writeAsStringSync('payload');
    final link = Link('${tmp.path}/link.bin');
    try {
      link.createSync(target.path);
    } on FileSystemException catch (e) {
      if (Platform.isWindows) {
        markTestSkipped('Windows symlinks require Developer Mode: $e');
        return;
      }
      rethrow;
    }
    final dstPath = '${tmp.path}/out.bin';

    expect(copyExecutableFile(link.path, dstPath), isNull);

    expect(
      FileSystemEntity.typeSync(dstPath, followLinks: false),
      FileSystemEntityType.file,
    );
    expect(File(dstPath).readAsStringSync(), 'payload');
  });

  test('overwrites an existing destination file', () {
    final src = File('${tmp.path}/new.bin')..writeAsStringSync('new-bytes');
    final dst = File('${tmp.path}/out.bin')..writeAsStringSync('old');

    expect(copyExecutableFile(src.path, dst.path), isNull);
    expect(dst.readAsStringSync(), 'new-bytes');
  });

  test('returns a clear error when source is missing', () {
    final String? error = copyExecutableFile(
      '${tmp.path}/missing.bin',
      '${tmp.path}/out.bin',
    );
    expect(error, contains('source file does not exist'));
    expect(File('${tmp.path}/out.bin').existsSync(), isFalse);
  });

  test(
    'CLI entrypoint runs directly under dartvm with wrong and valid args',
    () {
      final String script = args.isNotEmpty
          ? Runfiles.create().rlocation(args.single)
          : File.fromUri(Platform.script.resolve('copy_executable.dart')).path;
      final ProcessResult bad = Process.runSync(Platform.resolvedExecutable, [
        script,
      ]);
      expect(bad.exitCode, 64);
      expect(bad.stderr as String, contains('usage: copy_executable.dart'));

      final src = File('${tmp.path}/cli_src.sh')
        ..writeAsStringSync('#!/bin/sh\necho ok\n');
      final dst = '${tmp.path}/cli_dst.sh';
      final ProcessResult ok = Process.runSync(Platform.resolvedExecutable, [
        script,
        src.path,
        dst,
      ]);
      expect(ok.exitCode, 0, reason: '${ok.stdout}\n${ok.stderr}');
      expect(File(dst).readAsStringSync(), '#!/bin/sh\necho ok\n');
    },
  );
}
