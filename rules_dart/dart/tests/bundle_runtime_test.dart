/// End-to-end verification of built `dart_binary_bundle` directory outputs.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// The child's whole environment: none on POSIX. Windows refuses an empty
/// environment block (`The parameter is incorrect`) and needs `SYSTEMROOT`.
final Map<String, String> _childEnvironment = Platform.isWindows
    ? <String, String>{'SYSTEMROOT': Platform.environment['SYSTEMROOT'] ?? ''}
    : const <String, String>{};

const int _elfEMachineOffset = 18;
const int _elfMachineAarch64 = 183;

int _readElfMachine(File file) {
  final Uint8List bytes = file.readAsBytesSync();
  expect(bytes.length, greaterThan(20), reason: '${file.path} too small');
  expect(bytes.sublist(0, 4), <int>[0x7f, 0x45, 0x4c, 0x46]);
  return ByteData.sublistView(bytes)
      .getUint16(_elfEMachineOffset, Endian.little);
}

String _copyBundleToTemp(String srcDir, Directory tmpRoot, String name) {
  final dst = '${tmpRoot.path}/$name';
  if (Platform.isWindows) {
    final ProcessResult res = Process.runSync('robocopy', <String>[
      srcDir,
      dst,
      '/E',
    ]);
    // robocopy exits 0..7 on success.
    expect(res.exitCode, lessThan(8), reason: '${res.stderr}');
  } else {
    final ProcessResult res = Process.runSync('cp', <String>[
      '-rL',
      srcDir,
      dst,
    ]);
    expect(res.exitCode, 0, reason: '${res.stderr}');
  }
  return dst;
}

void main(List<String> args) {
  final runfiles = Runfiles.create();
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('bundle_runtime_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  final exeSuffix = Platform.isWindows ? '.exe' : '';

  test('plain exe bundle has only bin/ and runs after cp -rL', () {
    final String copied = _copyBundleToTemp(
      runfiles.rlocation(args[0]),
      tmp,
      'plain_exe',
    );
    expect(File('$copied/bin/bundle_plain_exe$exeSuffix').existsSync(), isTrue);
    expect(Directory('$copied/lib').existsSync(), isFalse);
    expect(Directory('$copied/share').existsSync(), isFalse);

    final ProcessResult run = Process.runSync(
      '$copied/bin/bundle_plain_exe$exeSuffix',
      const <String>[],
      workingDirectory: tmp.path,
      environment: _childEnvironment,
      includeParentEnvironment: false,
    );
    expect(run.exitCode, 0, reason: '${run.stderr}');
    expect((run.stdout as String).trim(), 'bundle-hello-ok');
  });

  test('aot-snapshot bundle places dartaotruntime beside .aot in bin/', () {
    final String copied = _copyBundleToTemp(
      runfiles.rlocation(args[1]),
      tmp,
      'plain_aot',
    );
    final runtime = '$copied/bin/dartaotruntime$exeSuffix';
    final aot = '$copied/bin/bundle_plain_aot.aot';
    expect(File(runtime).existsSync(), isTrue);
    expect(File(aot).existsSync(), isTrue);
    expect(Directory('$copied/lib').existsSync(), isFalse);

    final ProcessResult run = Process.runSync(
      runtime,
      <String>[aot],
      workingDirectory: tmp.path,
      environment: _childEnvironment,
      includeParentEnvironment: false,
    );
    expect(run.exitCode, 0, reason: '${run.stderr}');
    expect((run.stdout as String).trim(), 'bundle-hello-ok');
  });

  test('include_data = True copies data files under share/', () {
    final String copied = _copyBundleToTemp(
      runfiles.rlocation(args[2]),
      tmp,
      'with_data',
    );
    expect(File('$copied/bin/bundle_plain_exe$exeSuffix').existsSync(), isTrue);
    expect(
      File('$copied/share/dart/tests/bin/bundle_data.txt').readAsStringSync(),
      'hello-share-data\n',
    );
  });

  test('bundle with code_asset places shared library under lib/', () {
    final String copied = _copyBundleToTemp(
      runfiles.rlocation(args[3]),
      tmp,
      'with_asset',
    );
    expect(File('$copied/bin/bundle_asset_exe$exeSuffix').existsSync(), isTrue);
    final List<File> libFiles = Directory('$copied/lib')
        .listSync()
        .whereType<File>()
        .toList();
    expect(libFiles, isNotEmpty);
  });

  test(
    'linux-arm64 cross-compiled bundle contains aarch64 exe and library',
    () {
      if (args.length <= 4) return;
      final String dir = runfiles.rlocation(args[4]);
      final exe = File('$dir/bin/bundle_asset_exe');
      expect(exe.existsSync(), isTrue);
      expect(_readElfMachine(exe), _elfMachineAarch64);

      final List<File> libFiles = Directory('$dir/lib')
          .listSync()
          .whereType<File>()
          .toList();
      expect(libFiles, hasLength(1));
      expect(_readElfMachine(libFiles.single), _elfMachineAarch64);
    },
  );
}
