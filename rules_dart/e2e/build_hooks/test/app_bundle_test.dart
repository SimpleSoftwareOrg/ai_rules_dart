// Copies built sqlite3/build-hook bundles out of Bazel runfiles with `cp -rL`
// into a standalone temp directory and executes both `exe` and `aot-snapshot`
// bundles without RUNFILES_DIR.
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

final _runfiles = Runfiles.create();

String _rlocation(String path) => _runfiles.rlocation(path);

String _copyOutOfRunfiles(String src, Directory tmpRoot, String name) {
  final dst = '${tmpRoot.path}/$name';
  if (Platform.isWindows) {
    final res = Process.runSync('robocopy', [src, dst, '/E']);
    expect(res.exitCode, lessThan(8), reason: '${res.stderr}');
  } else {
    final res = Process.runSync('cp', ['-rL', src, dst]);
    expect(res.exitCode, 0, reason: '${res.stderr}');
  }
  return dst;
}

/// The child's whole environment: none on POSIX. Windows refuses an empty
/// environment block (`The parameter is incorrect`) and needs `SYSTEMROOT`.
final Map<String, String> _childEnvironment = Platform.isWindows
    ? <String, String>{'SYSTEMROOT': Platform.environment['SYSTEMROOT'] ?? ''}
    : const <String, String>{};

void main(List<String> args) {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('app_bundle_e2e_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  final exeSuffix = Platform.isWindows ? '.exe' : '';
  final libExt = Platform.isWindows
      ? '.dll'
      : (Platform.isMacOS ? '.dylib' : '.so');
  final libPrefix = Platform.isWindows ? '' : 'lib';

  test('exe bundle with sqlite3 and hooks runs outside Bazel runfiles', () {
    final copied = _copyOutOfRunfiles(_rlocation(args[0]), tmp, 'exe_bundle');
    expect(File('$copied/bin/app$exeSuffix').existsSync(), isTrue);
    expect(File('$copied/lib/${libPrefix}sqlite3$libExt').existsSync(), isTrue);
    expect(
      File('$copied/lib/${libPrefix}native_add$libExt').existsSync(),
      isTrue,
    );
    expect(
      File('$copied/lib/${libPrefix}native_link$libExt').existsSync(),
      isTrue,
    );
    expect(Directory('$copied/share').existsSync(), isFalse);

    final result = Process.runSync(
      '$copied/bin/app$exeSuffix',
      const [],
      workingDirectory: tmp.path,
      environment: _childEnvironment,
      includeParentEnvironment: false,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(LineSplitter.split(result.stdout as String), [
      'sqlite 3.53.4',
      'add 5',
      'times 42',
    ]);
  });

  test('aot-snapshot bundle places dartaotruntime beside .aot and runs', () {
    final copied = _copyOutOfRunfiles(_rlocation(args[1]), tmp, 'aot_bundle');
    final runtime = '$copied/bin/dartaotruntime$exeSuffix';
    final aot = '$copied/bin/app_aot.aot';
    expect(File(runtime).existsSync(), isTrue);
    expect(File(aot).existsSync(), isTrue);
    expect(File('$copied/lib/${libPrefix}sqlite3$libExt').existsSync(), isTrue);

    final result = Process.runSync(
      runtime,
      [aot],
      workingDirectory: tmp.path,
      environment: _childEnvironment,
      includeParentEnvironment: false,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(LineSplitter.split(result.stdout as String), [
      'sqlite 3.53.4',
      'add 5',
      'times 42',
    ]);
  });
}
