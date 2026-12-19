/// Unit tests for the nested-tool resolver the macOS stage-clean test uses.
///
/// These run on every host: each test creates a temporary directory and a
/// fake executable, and none runs a real Bazel. They cover the `BAZEL`
/// override, the supplied `PATH` lookup (including files that are present but
/// not executable) and the failure that names the tool and value tried, for
/// both `bazel` and `unzip`. The real rebuild assertion is macOS-only and runs
/// in the core `hello_world` leg of the macOS matrix in `flutter-full.yaml`.
library;

import 'dart:io';

import 'package:test/test.dart';

import 'bazel_client.dart';

/// Creates a temporary directory removed when the test ends.
Directory _tempDir() {
  final dir = Directory.systemTemp.createTempSync('bazel_client_');
  addTearDown(() {
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });
  return dir;
}

/// Writes a shell script named [name] in [directory] and returns it.
File _fakeFile(Directory directory, String name) =>
    File('${directory.path}${Platform.pathSeparator}$name')
      ..writeAsStringSync('#!/bin/sh\nexit 0\n');

/// Writes an empty executable named [name] in [directory] and returns it.
File _fakeExecutable(Directory directory, String name) {
  final file = _fakeFile(directory, name);
  if (!Platform.isWindows) {
    final result = Process.runSync('chmod', ['+x', file.path]);
    if (result.exitCode != 0) {
      throw StateError(
        'chmod +x ${file.path} failed with exit ${result.exitCode}: '
        '${result.stderr}',
      );
    }
  }
  return file;
}

void main() {
  test('BAZEL absolute path wins over bazel on PATH', () {
    final overrideDir = _tempDir();
    final pathDir = _tempDir();
    final override = _fakeExecutable(overrideDir, 'custom_bazel');
    _fakeExecutable(pathDir, 'bazel');
    final resolved = resolveBazelClient(
      environment: {'BAZEL': override.path, 'PATH': pathDir.path},
      step: 'unit test',
    );
    expect(resolved, override.path);
  });

  test('bazel is found on the supplied PATH when BAZEL is unset', () {
    final dir = _tempDir();
    final bazel = _fakeExecutable(dir, 'bazel');
    final resolved = resolveBazelClient(
      environment: {'PATH': dir.path},
      step: 'unit test',
    );
    expect(resolved, bazel.path);
  });

  test('an empty BAZEL falls back to bazel on PATH', () {
    final dir = _tempDir();
    final bazel = _fakeExecutable(dir, 'bazel');
    final resolved = resolveBazelClient(
      environment: {'BAZEL': '', 'PATH': dir.path},
      step: 'unit test',
    );
    expect(resolved, bazel.path);
  });

  test('a bare BAZEL name is resolved on the supplied PATH', () {
    final dir = _tempDir();
    final bazel = _fakeExecutable(dir, 'bazel');
    final resolved = resolveBazelClient(
      environment: {'BAZEL': 'bazel', 'PATH': dir.path},
      step: 'unit test',
    );
    expect(resolved, bazel.path);
  });

  test('a bare BAZEL name not on PATH fails with the value it tried', () {
    final dir = _tempDir();
    expect(
      () => resolveBazelClient(
        environment: {'BAZEL': 'bazel', 'PATH': dir.path},
        step: 'nested build',
      ),
      throwsA(
        isA<ToolUnavailable>()
            .having((error) => error.tool, 'tool', 'bazel')
            .having((error) => error.tried, 'tried', 'BAZEL=bazel')
            .having((error) => error.step, 'step', 'nested build'),
      ),
    );
  });

  test('missing bazel fails with the tool and value it tried', () {
    final dir = _tempDir();
    expect(
      () => resolveBazelClient(
        environment: {'PATH': dir.path},
        step: 'nested build',
      ),
      throwsA(
        isA<ToolUnavailable>()
            .having((error) => error.tool, 'tool', 'bazel')
            .having((error) => error.tried, 'tried', contains(dir.path))
            .having((error) => error.step, 'step', 'nested build'),
      ),
    );
  });

  test('missing unzip fails with the tool and value it tried', () {
    final dir = _tempDir();
    expect(
      () => resolveHostTool(
        tool: 'unzip',
        environment: {'PATH': dir.path},
        step: 'unzip App.framework.zip',
      ),
      throwsA(
        isA<ToolUnavailable>()
            .having((error) => error.tool, 'tool', 'unzip')
            .having((error) => error.tried, 'tried', contains(dir.path))
            .having((error) => error.step, 'step', 'unzip App.framework.zip'),
      ),
    );
  });

  if (!Platform.isWindows) {
    test('a non-executable BAZEL fails with the value it tried', () {
      final dir = _tempDir();
      final file = _fakeFile(dir, 'not_executable_bazel');
      expect(
        () => resolveBazelClient(
          environment: {'BAZEL': file.path},
          step: 'nested build',
        ),
        throwsA(
          isA<ToolUnavailable>()
              .having((error) => error.tool, 'tool', 'bazel')
              .having((error) => error.tried, 'tried', contains(file.path))
              .having((error) => error.step, 'step', 'nested build'),
        ),
      );
    });

    test('a non-executable bazel on PATH is named when none is usable', () {
      final dir = _tempDir();
      final file = _fakeFile(dir, 'bazel');
      expect(
        () => resolveBazelClient(
          environment: {'PATH': dir.path},
          step: 'nested build',
        ),
        throwsA(
          isA<ToolUnavailable>()
              .having((error) => error.tool, 'tool', 'bazel')
              .having((error) => error.tried, 'tried', contains(file.path))
              .having(
                (error) => error.tried,
                'tried says not executable',
                contains('not executable'),
              )
              .having((error) => error.step, 'step', 'nested build'),
        ),
      );
    });

    test('a non-executable unzip on PATH is named when none is usable', () {
      final dir = _tempDir();
      final file = _fakeFile(dir, 'unzip');
      expect(
        () => resolveHostTool(
          tool: 'unzip',
          environment: {'PATH': dir.path},
          step: 'unzip App.framework.zip',
        ),
        throwsA(
          isA<ToolUnavailable>()
              .having((error) => error.tool, 'tool', 'unzip')
              .having((error) => error.tried, 'tried', contains(file.path))
              .having(
                (error) => error.tried,
                'tried says not executable',
                contains('not executable'),
              )
              .having((error) => error.step, 'step', 'unzip App.framework.zip'),
        ),
      );
    });
  }

  test('a spawn failure names the executable it tried', () {
    final dir = _tempDir();
    final missing = '${dir.path}${Platform.pathSeparator}missing_bazel';
    expect(
      () => runHostTool(
        executable: missing,
        args: const [],
        step: 'nested build',
      ),
      throwsA(
        isA<ToolUnavailable>()
            .having((error) => error.tool, 'tool', missing)
            .having((error) => error.step, 'step', 'nested build'),
      ),
    );
  });

  group('parseDfMountPoint', () {
    const header =
        'Filesystem   512-blocks      Used Available Capacity  Mounted on';

    test('parses root mount point', () {
      const stdout =
          '$header\n'
          '/dev/disk3s1s1 965595304 20286336 694885808     3%    /\n';
      expect(parseDfMountPoint(stdout), '/');
    });

    test('parses /System/Volumes/Data', () {
      const stdout =
          '$header\n'
          '/dev/disk3s5 965595304 250000000 694885808    27%    '
          '/System/Volumes/Data\n';
      expect(parseDfMountPoint(stdout), '/System/Volumes/Data');
    });

    test('parses external volume mount point', () {
      const stdout =
          '$header\n'
          '/dev/disk4s1 1953525168 412345678 1541179490    22%    '
          '/Volumes/SSD\n';
      expect(parseDfMountPoint(stdout), '/Volumes/SSD');
    });

    test('parses mount point containing spaces and trims trailing spaces', () {
      const stdout =
          '$header\n'
          '/dev/disk4s1 1953525168 412345678 1541179490    22%    '
          '/Volumes/Mac SSD   \n';
      expect(parseDfMountPoint(stdout), '/Volumes/Mac SSD');
    });

    test('preserves internal repeated spaces and handles CRLF', () {
      const stdout =
          '$header\r\n'
          '/dev/disk4s1 100 50 50 50% /Volumes/My  Mac SSD\r\n';
      expect(parseDfMountPoint(stdout), '/Volumes/My  Mac SSD');
    });

    test('returns null on empty or header-only output', () {
      expect(parseDfMountPoint(''), isNull);
      expect(parseDfMountPoint('   \n\n  '), isNull);
      expect(parseDfMountPoint('$header\n'), isNull);
    });

    test('returns null when line 2 has fewer than six fields', () {
      expect(parseDfMountPoint('$header\n/dev/disk1 100 50 50\n'), isNull);
      expect(
        parseDfMountPoint('$header\n/dev/disk1 100 50 50 50%   \n'),
        isNull,
      );
    });
  });

  group('macosTempItemsWritableArgs', () {
    const header =
        'Filesystem   512-blocks      Used Available Capacity  Mounted on';

    HostToolRunner fakeDf(
      String stdout, {
      int exitCode = 0,
      String stderr = '',
      void Function(String executable, List<String> args, String step)? onCall,
    }) =>
        ({
          required executable,
          required args,
          required step,
          workingDirectory,
        }) {
          onCall?.call(executable, args, step);
          return ProcessResult(0, exitCode, stdout, stderr);
        };

    test('returns empty list and skips df on non-macOS hosts', () {
      final dir = _tempDir();
      var called = false;
      final args = macosTempItemsWritableArgs(
        '${dir.path}/output_base',
        environment: const {},
        isMacOS: false,
        runTool: fakeDf('', onCall: (_, _, _) => called = true),
      );
      expect(args, isEmpty);
      expect(called, isFalse);
    });

    test('returns empty list for root and /System/Volumes/Data', () {
      final dir = _tempDir();
      final df = _fakeExecutable(dir, 'df');
      for (final mount in const ['/', '/System/Volumes/Data']) {
        final args = macosTempItemsWritableArgs(
          dir.path,
          environment: {'PATH': dir.path},
          isMacOS: true,
          runTool: fakeDf(
            '$header\n/dev/disk3s1 100 50 50 50% $mount\n',
            onCall: (executable, dfArgs, _) {
              expect(executable, df.path);
              expect(dfArgs, ['-P', dir.path]);
            },
          ),
        );
        expect(args, isEmpty, reason: 'expected no flags for $mount');
      }
    });

    test('returns sandbox_writable_path for external volume', () {
      final dir = _tempDir();
      final df = _fakeExecutable(dir, 'df');
      final args = macosTempItemsWritableArgs(
        dir.path,
        environment: {'PATH': dir.path},
        isMacOS: true,
        runTool: fakeDf(
          '$header\n/dev/disk4s1 100 50 50 50% /Volumes/SSD\n',
          onCall: (executable, dfArgs, _) {
            expect(executable, df.path);
            expect(dfArgs, ['-P', dir.path]);
          },
        ),
        directoryExists: (path) => path == '/Volumes/SSD/.TemporaryItems',
      );
      expect(args, ['--sandbox_writable_path=/Volumes/SSD/.TemporaryItems']);
    });

    test('preserves spaces in volume mount point', () {
      final dir = _tempDir();
      _fakeExecutable(dir, 'df');
      final args = macosTempItemsWritableArgs(
        dir.path,
        environment: {'PATH': dir.path},
        isMacOS: true,
        runTool: fakeDf(
          '$header\n/dev/disk4s1 100 50 50 50% /Volumes/Mac SSD\n',
        ),
        directoryExists: (path) => path == '/Volumes/Mac SSD/.TemporaryItems',
      );
      expect(args, [
        '--sandbox_writable_path=/Volumes/Mac SSD/.TemporaryItems',
      ]);
    });

    test('returns empty list when external .TemporaryItems is missing', () {
      final dir = _tempDir();
      _fakeExecutable(dir, 'df');
      final args = macosTempItemsWritableArgs(
        dir.path,
        environment: {'PATH': dir.path},
        isMacOS: true,
        runTool: fakeDf(
          '$header\n/dev/disk4s1 100 50 50 50% /Volumes/SSD\n',
        ),
        directoryExists: (_) => false,
      );
      expect(args, isEmpty);
    });

    test('checks real .TemporaryItems directory existence on disk', () {
      final dir = _tempDir();
      _fakeExecutable(dir, 'df');
      final missing = macosTempItemsWritableArgs(
        dir.path,
        environment: {'PATH': dir.path},
        isMacOS: true,
        runTool: fakeDf(
          '$header\n/dev/disk4s1 100 50 50 50% ${dir.path}\n',
        ),
      );
      expect(missing, isEmpty);

      Directory('${dir.path}/.TemporaryItems').createSync();
      final present = macosTempItemsWritableArgs(
        dir.path,
        environment: {'PATH': dir.path},
        isMacOS: true,
        runTool: fakeDf(
          '$header\n/dev/disk4s1 100 50 50 50% ${dir.path}\n',
        ),
      );
      expect(present, ['--sandbox_writable_path=${dir.path}/.TemporaryItems']);
    });

    test('walks to existing ancestor when outputBase does not exist yet', () {
      final dir = _tempDir();
      _fakeExecutable(dir, 'df');
      for (final missing in [
        '${dir.path}/nested/output_base',
        '${dir.path}/nested/output_base/',
      ]) {
        late List<String> seenArgs;
        final args = macosTempItemsWritableArgs(
          missing,
          environment: {'PATH': dir.path},
          isMacOS: true,
          runTool: fakeDf(
            '$header\n/dev/disk4s1 100 50 50 50% /Volumes/SSD\n',
            onCall: (_, dfArgs, _) => seenArgs = dfArgs,
          ),
          directoryExists: (path) => path == '/Volumes/SSD/.TemporaryItems',
        );
        expect(seenArgs, ['-P', dir.path]);
        expect(args, ['--sandbox_writable_path=/Volumes/SSD/.TemporaryItems']);
      }
    });

    test(
      'returns empty list when df exits non-zero or output is malformed',
      () {
        final dir = _tempDir();
        _fakeExecutable(dir, 'df');
        final failed = macosTempItemsWritableArgs(
          dir.path,
          environment: {'PATH': dir.path},
          isMacOS: true,
          runTool: fakeDf(
            '$header\n/dev/disk4s1 100 50 50 50% /Volumes/SSD\n',
            exitCode: 1,
            stderr: 'err',
          ),
        );
        expect(failed, isEmpty);

        final malformed = macosTempItemsWritableArgs(
          dir.path,
          environment: {'PATH': dir.path},
          isMacOS: true,
          runTool: fakeDf('unexpected output\n'),
        );
        expect(malformed, isEmpty);
      },
    );

    test('throws ToolUnavailable when df is missing on macOS', () {
      final dir = _tempDir();
      expect(
        () => macosTempItemsWritableArgs(
          dir.path,
          environment: {'PATH': dir.path},
          step: 'first build',
          isMacOS: true,
        ),
        throwsA(
          isA<ToolUnavailable>()
              .having((error) => error.tool, 'tool', 'df')
              .having((error) => error.step, 'step', 'first build'),
        ),
      );
    });
  });
}
