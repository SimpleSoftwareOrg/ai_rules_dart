import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'source_files.dart';

void main() {
  late Directory temp;
  late Directory generatedDir;
  late Directory workspaceDir;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('source_files_test.');
    generatedDir = Directory('${temp.path}/gen')..createSync();
    workspaceDir = Directory('${temp.path}/ws')..createSync();
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  String writeFile(Directory root, String rel, List<int> bytes) {
    final file = File(joinNativePath(root.path, rel));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes);
    return file.path;
  }

  test('joinNativePath handles POSIX and Windows separators', () {
    expect(
      joinNativePath(
        r'C:\repo\ws',
        'pkgs/app/lib/user.g.dart',
        separator: r'\',
      ),
      r'C:\repo\ws\pkgs\app\lib\user.g.dart',
    );
    expect(
      joinNativePath(
        r'C:\repo\ws\',
        './pkgs/app/lib/user.g.dart',
        separator: r'\',
      ),
      r'C:\repo\ws\pkgs\app\lib\user.g.dart',
    );
    expect(
      joinNativePath('/tmp/ws', 'lib/user.g.dart', separator: '/'),
      '/tmp/ws/lib/user.g.dart',
    );
    expect(joinNativePath('/tmp/ws/', '', separator: '/'), '/tmp/ws/');
  });

  test('update creates missing parent directories and writable files', () {
    final String genPath = writeFile(
      generatedDir,
      'user.g.dart',
      utf8.encode('// generated\n'),
    );
    if (!Platform.isWindows) {
      // Bazel marks build outputs read-only + executable (0555).
      Process.runSync('chmod', ['555', genPath]);
    }

    final config = SourceFilesConfig(
      mode: SourceFilesMode.update,
      updateCommand: 'bazel run //app:gen.update',
      entries: [
        SourceFileEntry(
          workspacePath: 'app/lib/src/user.g.dart',
          generated: genPath,
        ),
      ],
    );
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = runSourceFilesUpdate(
      config,
      workspaceDir: workspaceDir.path,
      resolveRunfile: (p) => p,
      stdoutSink: out,
      stderrSink: err,
    );

    expect(code, 0);
    expect(err.toString(), isEmpty);
    expect(out.toString(), contains('Updated app/lib/src/user.g.dart'));
    expect(out.toString(), contains('Updated 1 file (0 unchanged)'));

    final dest = File(
      joinNativePath(workspaceDir.path, 'app/lib/src/user.g.dart'),
    );
    expect(dest.existsSync(), isTrue);
    expect(dest.readAsStringSync(), '// generated\n');
    if (!Platform.isWindows) {
      final int mode = dest.statSync().mode;
      expect(mode & 0x80, isNonZero, reason: 'workspace copy must be writable');
      expect(
        mode & 0x40,
        0,
        reason: 'non-script output must not be executable',
      );
    }
  });

  test('update strips read-only bit and preserves existing executable bit', () {
    final String gen1 = writeFile(
      generatedDir,
      'a.g.dart',
      utf8.encode('new-a\n'),
    );
    final String gen2 = writeFile(
      generatedDir,
      'run.sh',
      utf8.encode('#!/bin/sh\necho hi\n'),
    );
    final String gen3 = writeFile(
      generatedDir,
      'new_tool.sh',
      utf8.encode('#!/bin/sh\n'),
    );

    final String dest1 = writeFile(
      workspaceDir,
      'lib/a.g.dart',
      utf8.encode('old-a\n'),
    );
    final String dest2 = writeFile(
      workspaceDir,
      'bin/run.sh',
      utf8.encode('#!/bin/sh\necho old\n'),
    );

    if (!Platform.isWindows) {
      Process.runSync('chmod', ['444', dest1]);
      Process.runSync('chmod', ['755', dest2]);
    }

    final config = SourceFilesConfig(
      mode: SourceFilesMode.update,
      updateCommand: 'bazel run //:gen.update',
      entries: [
        SourceFileEntry(workspacePath: 'lib/a.g.dart', generated: gen1),
        SourceFileEntry(workspacePath: 'bin/run.sh', generated: gen2),
        SourceFileEntry(
          workspacePath: 'bin/new_tool.sh',
          generated: gen3,
          executable: true,
        ),
      ],
    );
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = runSourceFilesUpdate(
      config,
      workspaceDir: workspaceDir.path,
      resolveRunfile: (p) => p,
      stdoutSink: out,
      stderrSink: err,
    );

    expect(code, 0);
    expect(File(dest1).readAsStringSync(), 'new-a\n');
    expect(File(dest2).readAsStringSync(), '#!/bin/sh\necho hi\n');
    if (!Platform.isWindows) {
      expect(File(dest1).statSync().mode & 0x80, isNonZero);
      expect(File(dest2).statSync().mode & 0x40, isNonZero);
      final dest3 = File(joinNativePath(workspaceDir.path, 'bin/new_tool.sh'));
      expect(dest3.statSync().mode & 0x40, isNonZero);
    }

    // Running again reports all 3 unchanged.
    final out2 = StringBuffer();
    final int code2 = runSourceFilesUpdate(
      config,
      workspaceDir: workspaceDir.path,
      resolveRunfile: (p) => p,
      stdoutSink: out2,
      stderrSink: err,
    );
    expect(code2, 0);
    expect(out2.toString(), contains('Updated 0 files (3 unchanged)'));
  });

  test(
    'update reports stale generated-looking files without deleting them',
    () {
      final String genPath = writeFile(
        generatedDir,
        'a.g.dart',
        utf8.encode('a\n'),
      );
      writeFile(workspaceDir, 'pkg/lib/a.g.dart', utf8.encode('a\n'));
      final String staleDart = writeFile(
        workspaceDir,
        'pkg/lib/removed.g.dart',
        utf8.encode('stale\n'),
      );
      final String staleCandidate = writeFile(
        workspaceDir,
        'pkg/lib/custom.txt',
        utf8.encode('stale-custom\n'),
      );
      // Child Bazel package must not be scanned by parent package.
      final String childPkgFile = writeFile(
        workspaceDir,
        'pkg/child/lib/child.g.dart',
        utf8.encode('child\n'),
      );
      writeFile(workspaceDir, 'pkg/child/BUILD.bazel', utf8.encode(''));

      final config = SourceFilesConfig(
        mode: SourceFilesMode.update,
        updateCommand: 'bazel run //pkg:gen.update',
        entries: [
          SourceFileEntry(
            workspacePath: 'pkg/lib/a.g.dart',
            generated: genPath,
          ),
        ],
        staleCandidates: const ['pkg/lib/custom.txt'],
        scanDir: 'pkg',
        staleSuffixes: const ['.g.dart', '.freezed.dart'],
      );

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = runSourceFilesUpdate(
        config,
        workspaceDir: workspaceDir.path,
        resolveRunfile: (p) => p,
        stdoutSink: out,
        stderrSink: err,
      );

      expect(code, 0);
      expect(err.toString(), contains('pkg/lib/removed.g.dart'));
      expect(err.toString(), contains('pkg/lib/custom.txt'));
      expect(err.toString(), isNot(contains('child.g.dart')));
      expect(
        File(staleDart).existsSync(),
        isTrue,
        reason: 'must not delete stale files',
      );
      expect(File(staleCandidate).existsSync(), isTrue);
      expect(File(childPkgFile).existsSync(), isTrue);
    },
  );

  test('check passes when committed files match generated files', () {
    final String gen1 = writeFile(
      generatedDir,
      'a.g.dart',
      utf8.encode('same\n'),
    );
    final String com1 = writeFile(
      workspaceDir,
      'a.g.dart',
      utf8.encode('same\n'),
    );
    final String genBin = writeFile(generatedDir, 'data.bin', [
      0xff,
      0x00,
      0xfe,
    ]);
    final String comBin = writeFile(workspaceDir, 'data.bin', [
      0xff,
      0x00,
      0xfe,
    ]);

    final config = SourceFilesConfig(
      mode: SourceFilesMode.check,
      updateCommand: 'bazel run //:gen.update',
      entries: [
        SourceFileEntry(
          workspacePath: 'lib/a.g.dart',
          generated: gen1,
          committed: com1,
        ),
        SourceFileEntry(
          workspacePath: 'assets/data.bin',
          generated: genBin,
          committed: comBin,
        ),
      ],
    );
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = runSourceFilesCheck(
      config,
      resolveRunfile: (p) => p,
      stdoutSink: out,
      stderrSink: err,
    );

    expect(code, 0);
    expect(out.toString(), contains('Checked 2 files: all up to date.'));
    expect(err.toString(), isEmpty);
  });

  test('check fails on stale text/binary files and missing files with update command', () {
    final String genText = writeFile(
      generatedDir,
      'a.g.dart',
      utf8.encode('line1\nnew\n'),
    );
    final String comText = writeFile(
      workspaceDir,
      'a.g.dart',
      utf8.encode('line1\nold\n'),
    );
    final String genBin = writeFile(generatedDir, 'data.bin', [0xff, 0x01]);
    final String comBin = writeFile(workspaceDir, 'data.bin', [
      0xff,
      0x02,
      0x03,
    ]);
    final String genMissing = writeFile(
      generatedDir,
      'missing.g.dart',
      utf8.encode('hello\n'),
    );

    final config = SourceFilesConfig(
      mode: SourceFilesMode.check,
      updateCommand: 'bazel run //pkgs/app:gen.update',
      entries: [
        SourceFileEntry(
          workspacePath: 'pkgs/app/lib/a.g.dart',
          generated: genText,
          committed: comText,
        ),
        SourceFileEntry(
          workspacePath: 'pkgs/app/assets/data.bin',
          generated: genBin,
          committed: comBin,
        ),
        SourceFileEntry(
          workspacePath: 'pkgs/app/lib/missing.g.dart',
          generated: genMissing,
        ),
      ],
    );
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = runSourceFilesCheck(
      config,
      resolveRunfile: (p) => p,
      stdoutSink: out,
      stderrSink: err,
    );

    expect(code, 1);
    final errors = err.toString();
    expect(
      errors,
      contains('Out-of-date checked-in file: pkgs/app/lib/a.g.dart'),
    );
    expect(errors, contains('-old'));
    expect(errors, contains('+new'));
    expect(
      errors,
      contains('Out-of-date checked-in file: pkgs/app/assets/data.bin'),
    );
    expect(
      errors,
      contains(
        'Binary files a/pkgs/app/assets/data.bin (3 bytes) and b/pkgs/app/assets/data.bin (2 bytes) differ',
      ),
    );
    expect(
      errors,
      contains('Missing checked-in file: pkgs/app/lib/missing.g.dart'),
    );
    expect(errors, contains('bazel run //pkgs/app:gen.update'));
  });

  test('CLI reads config from env or --config and requires workspace in update mode', () {
    final String gen = writeFile(generatedDir, 'u.g.dart', utf8.encode('v1\n'));
    final String cfgPath = writeFile(
      temp,
      'cfg.json',
      utf8.encode(
        jsonEncode({
          'mode': 'update',
          'update_command': 'bazel run //:gen.update',
          'entries': [
            {'workspace_path': 'lib/u.g.dart', 'generated': gen},
          ],
        }),
      ),
    );

    final errNoWs = StringBuffer();
    expect(
      runSourceFilesCli(
        ['--config=$cfgPath'],
        environment: const {},
        stderrSink: errNoWs,
      ),
      1,
    );
    expect(
      errNoWs.toString(),
      contains('BUILD_WORKSPACE_DIRECTORY is not set'),
    );

    final out = StringBuffer();
    final err = StringBuffer();
    expect(
      runSourceFilesCli(
        const [],
        environment: {
          sourceFilesConfigEnv: cfgPath,
          'BUILD_WORKSPACE_DIRECTORY': workspaceDir.path,
        },
        stdoutSink: out,
        stderrSink: err,
      ),
      0,
    );
    expect(
      File(joinNativePath(workspaceDir.path, 'lib/u.g.dart'))
          .readAsStringSync(),
      'v1\n',
    );
  });

  test(
    'check reports staleCandidates warnings and line-ending differences',
    () {
      final String genLf = writeFile(
        generatedDir,
        'crlf.g.dart',
        utf8.encode('line1\nline2\n'),
      );
      final String comCrlf = writeFile(
        workspaceDir,
        'crlf.g.dart',
        utf8.encode('line1\r\nline2\r\n'),
      );
      final String genOk = writeFile(
        generatedDir,
        'ok.g.dart',
        utf8.encode('ok\n'),
      );
      final String comOk = writeFile(
        workspaceDir,
        'ok.g.dart',
        utf8.encode('ok\n'),
      );

      final outStale = StringBuffer();
      final errStale = StringBuffer();
      final int codeStale = runSourceFilesCheck(
        SourceFilesConfig(
          mode: SourceFilesMode.check,
          updateCommand: 'bazel run //:gen.update',
          entries: [
            SourceFileEntry(
              workspacePath: 'lib/ok.g.dart',
              generated: genOk,
              committed: comOk,
            ),
          ],
          staleCandidates: const ['lib/removed.g.dart'],
        ),
        resolveRunfile: (p) => p,
        stdoutSink: outStale,
        stderrSink: errStale,
      );
      expect(codeStale, 0);
      expect(
        errStale.toString(),
        contains(
          'Warning: lib/removed.g.dart looks like a generated file that is no longer in outputs (not deleted).',
        ),
      );

      final outCrlf = StringBuffer();
      final errCrlf = StringBuffer();
      final int codeCrlf = runSourceFilesCheck(
        SourceFilesConfig(
          mode: SourceFilesMode.check,
          updateCommand: 'bazel run //:gen.update',
          entries: [
            SourceFileEntry(
              workspacePath: 'lib/crlf.g.dart',
              generated: genLf,
              committed: comCrlf,
            ),
          ],
        ),
        resolveRunfile: (p) => p,
        stdoutSink: outCrlf,
        stderrSink: errCrlf,
      );
      expect(codeCrlf, 1);
      expect(
        errCrlf.toString(),
        contains('(trailing newline or line-ending difference)'),
      );
    },
  );

  test('rejects path traversal, drive prefixes, and leading slashes', () {
    for (final bad in [
      '../outside.g.dart',
      'lib/../../outside.g.dart',
      '/etc/passwd',
      r'\outside.g.dart',
      'C:outside.g.dart',
      'C:/outside.g.dart',
    ]) {
      expect(
        () => normalizePosixPath(bad),
        throwsFormatException,
        reason: 'expected FormatException for $bad',
      );
      expect(
        () => SourceFilesConfig.fromJson({
          'mode': 'update',
          'update_command': 'bazel run //:gen.update',
          'entries': [
            {'workspace_path': bad, 'generated': 'gen/a.dart'},
          ],
        }),
        throwsFormatException,
      );
    }
    expect(
      () => SourceFilesConfig.fromJson({
        'mode': 'update',
        'update_command': 'bazel run //:gen.update',
        'entries': const <Map<String, Object?>>[],
        'scan_dir': '../outside',
      }),
      throwsFormatException,
    );
  });

  test('rejects symlink directory and file escapes outside workspaceDir', () {
    final outsideDir = Directory('${temp.path}/outside')..createSync();
    final String outsideFile = writeFile(
      outsideDir,
      'secret.txt',
      utf8.encode('original\n'),
    );
    final String genPath = writeFile(
      generatedDir,
      'evil.g.dart',
      utf8.encode('overwritten\n'),
    );

    // Intermediate symlink directory pointing outside workspaceDir.
    Link('${workspaceDir.path}/escape_dir').createSync(outsideDir.path);
    final errDir = StringBuffer();
    final int codeDir = runSourceFilesUpdate(
      SourceFilesConfig(
        mode: SourceFilesMode.update,
        updateCommand: 'bazel run //:gen.update',
        entries: [
          SourceFileEntry(
            workspacePath: 'escape_dir/sub/new.g.dart',
            generated: genPath,
          ),
        ],
      ),
      workspaceDir: workspaceDir.path,
      resolveRunfile: (p) => p,
      stderrSink: errDir,
    );
    expect(codeDir, 1);
    expect(errDir.toString(), contains('symlink'));
    expect(
      File('${outsideDir.path}/sub/new.g.dart').existsSync(),
      isFalse,
      reason: 'must not create directories/files through symlink escape',
    );

    // Target file symlink pointing outside workspaceDir.
    Directory('${workspaceDir.path}/lib').createSync(recursive: true);
    Link('${workspaceDir.path}/lib/link.g.dart').createSync(outsideFile);
    final errFile = StringBuffer();
    final int codeFile = runSourceFilesUpdate(
      SourceFilesConfig(
        mode: SourceFilesMode.update,
        updateCommand: 'bazel run //:gen.update',
        entries: [
          SourceFileEntry(workspacePath: 'lib/link.g.dart', generated: genPath),
        ],
      ),
      workspaceDir: workspaceDir.path,
      resolveRunfile: (p) => p,
      stderrSink: errFile,
    );
    expect(codeFile, 1);
    expect(errFile.toString(), contains('symlink'));
    expect(
      File(outsideFile).readAsStringSync(),
      'original\n',
      reason: 'must not overwrite file outside workspaceDir via symlink',
    );

    // findStaleFiles rejects symlink scan_dir pointing outside workspaceDir.
    expect(
      () => findStaleFiles(
        const SourceFilesConfig(
          mode: SourceFilesMode.update,
          updateCommand: 'bazel run //:gen.update',
          entries: [],
          scanDir: 'escape_dir',
          staleSuffixes: ['.g.dart'],
        ),
        workspaceDir: workspaceDir.path,
      ),
      throwsA(isA<FileSystemException>()),
    );
  });
}
