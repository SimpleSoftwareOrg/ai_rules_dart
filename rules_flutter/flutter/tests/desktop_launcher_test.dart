/// Runtime and template checks for the desktop `bazel run` launcher scripts.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

String _expandTemplate(
  String template, {
  required String appExe,
  required String bundleRlocation,
  required String targetOs,
  required String targetOsLabel,
}) {
  String escapeKey(String value) =>
      value.replaceAll(r'\', r'\b').replaceAll(' ', r'\s');

  final exeRlocation = '$bundleRlocation/$appExe';
  return template
      .replaceAll('@APP_EXE@', appExe)
      .replaceAll('@BUNDLE_RLOCATION@', bundleRlocation)
      .replaceAll('@BUNDLE_RLOCATION_ESCAPED@', escapeKey(bundleRlocation))
      .replaceAll(
        '@BUNDLE_RLOCATION_WIN@',
        bundleRlocation.replaceAll('/', r'\'),
      )
      .replaceAll('@EXE_RLOCATION@', exeRlocation)
      .replaceAll('@EXE_RLOCATION_ESCAPED@', escapeKey(exeRlocation))
      .replaceAll('@TARGET_OS@', targetOs)
      .replaceAll('@TARGET_OS_LABEL@', targetOsLabel);
}

void _writeExecutableStub(String path, {required int exitCode}) {
  final file = File(path)..createSync(recursive: true);
  file.writeAsStringSync('''
#!/bin/sh
echo "EXEC:\$0"
for arg in "\$@"; do
  echo "ARG:\$arg"
done
exit $exitCode
''');
  final ProcessResult chmod = Process.runSync('chmod', ['+x', path]);
  if (chmod.exitCode != 0) {
    fail('chmod +x failed: ${chmod.stderr}');
  }
}

void main() {
  final runfiles = Runfiles.create();
  final String shTemplatePath = runfiles.rlocation(
    Platform.environment['DESKTOP_LAUNCHER_SH']!,
  );
  final String batTemplatePath = runfiles.rlocation(
    Platform.environment['DESKTOP_LAUNCHER_BAT']!,
  );
  final String shTemplate = File(shTemplatePath).readAsStringSync();
  final String batTemplate = File(batTemplatePath).readAsStringSync();

  group('POSIX desktop launcher (.sh)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('desktop_launcher_test_');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('launches app via RUNFILES_DIR, forwards args, returns exit code', () {
      if (Platform.isWindows) return;

      const rlocation = '_main/pkg/my_target/Different Name';
      final runfilesDir = Directory('${tempDir.path}/runfiles');
      final appPath = '${runfilesDir.path}/$rlocation/Different Name';
      _writeExecutableStub(appPath, exitCode: 42);

      final launcher = File('${tempDir.path}/my_target.sh')
        ..writeAsStringSync(
          _expandTemplate(
            shTemplate,
            appExe: 'Different Name',
            bundleRlocation: rlocation,
            targetOs: 'linux',
            targetOsLabel: 'Linux',
          ),
        );

      final ProcessResult result = Process.runSync(
        '/bin/sh',
        [launcher.path, '--alpha', 'two words', '--omega'],
        includeParentEnvironment: false,
        environment: {
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          'RUNFILES_DIR': runfilesDir.path,
        },
      );

      expect(result.exitCode, equals(42));
      expect(result.stderr, isEmpty);
      expect(
        result.stdout.toString().trim().split('\n'),
        equals([
          'EXEC:$appPath',
          'ARG:--alpha',
          'ARG:two words',
          'ARG:--omega',
        ]),
      );
    });

    test(r'resolves bundle via $0.runfiles and TEST_SRCDIR fallback', () {
      if (Platform.isWindows) return;

      const rlocation = '_main/app_target/app_bin';
      final launcher = File('${tempDir.path}/app_target.sh')
        ..writeAsStringSync(
          _expandTemplate(
            shTemplate,
            appExe: 'app_bin',
            bundleRlocation: rlocation,
            targetOs: 'linux',
            targetOsLabel: 'Linux',
          ),
        );
      final dotRunfilesApp = '${launcher.path}.runfiles/$rlocation/app_bin';
      _writeExecutableStub(dotRunfilesApp, exitCode: 0);

      final ProcessResult dotRunfilesRes = Process.runSync(
        '/bin/sh',
        [launcher.path, '--via-dot-runfiles'],
        includeParentEnvironment: false,
        environment: {'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin'},
      );
      expect(dotRunfilesRes.exitCode, equals(0));
      expect(dotRunfilesRes.stdout, contains('ARG:--via-dot-runfiles'));

      Directory('${launcher.path}.runfiles').deleteSync(recursive: true);
      final testSrcDir = Directory('${tempDir.path}/test_srcdir');
      final testSrcApp = '${testSrcDir.path}/$rlocation/app_bin';
      _writeExecutableStub(testSrcApp, exitCode: 0);

      final ProcessResult testSrcRes = Process.runSync(
        '/bin/sh',
        [launcher.path, '--via-test-srcdir'],
        includeParentEnvironment: false,
        environment: {
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          'TEST_SRCDIR': testSrcDir.path,
        },
      );
      expect(testSrcRes.exitCode, equals(0));
      expect(testSrcRes.stdout, contains('ARG:--via-test-srcdir'));
    });

    test('resolves manifest-only TreeArtifact directory with spaces', () {
      if (Platform.isWindows) return;

      const rlocation = '_main/pkg/app_target/My App';
      final realBundleDir = '${tempDir.path}/real dir/My App';
      final appPath = '$realBundleDir/My App';
      _writeExecutableStub(appPath, exitCode: 0);

      final manifest = File('${tempDir.path}/MANIFEST')
        ..writeAsStringSync(
          'other_key /does/not/exist\n'
          ' _main/pkg/app_target/My\\sApp $realBundleDir\n',
        );

      final launcher = File('${tempDir.path}/app_target.sh')
        ..writeAsStringSync(
          _expandTemplate(
            shTemplate,
            appExe: 'My App',
            bundleRlocation: rlocation,
            targetOs: 'linux',
            targetOsLabel: 'Linux',
          ),
        );

      final ProcessResult result = Process.runSync(
        '/bin/sh',
        [launcher.path, '--from-manifest'],
        includeParentEnvironment: false,
        environment: {
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          'RUNFILES_MANIFEST_FILE': manifest.path,
        },
      );

      expect(result.exitCode, equals(0), reason: '${result.stderr}');
      expect(result.stdout, contains('EXEC:$appPath'));
      expect(result.stdout, contains('ARG:--from-manifest'));
    });

    test('resolves manifest-only individual file entry inside bundle', () {
      if (Platform.isWindows) return;

      const rlocation = '_main/pkg/app_target/My App';
      final realBundleDir = '${tempDir.path}/out dir/My App';
      final appPath = '$realBundleDir/My App';
      _writeExecutableStub(appPath, exitCode: 7);

      final manifest = File('${tempDir.path}/MANIFEST')
        ..writeAsStringSync(
          ' _main/pkg/app_target/My\\sApp/My\\sApp $appPath\n',
        );

      final launcher = File('${tempDir.path}/app_target.sh')
        ..writeAsStringSync(
          _expandTemplate(
            shTemplate,
            appExe: 'My App',
            bundleRlocation: rlocation,
            targetOs: 'linux',
            targetOsLabel: 'Linux',
          ),
        );

      final ProcessResult result = Process.runSync(
        '/bin/sh',
        [launcher.path],
        includeParentEnvironment: false,
        environment: {
          'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
          'RUNFILES_MANIFEST_FILE': manifest.path,
        },
      );

      expect(result.exitCode, equals(7), reason: '${result.stderr}');
      expect(result.stdout, contains('EXEC:$appPath'));
    });

    test('refuses cross-OS Windows app on Linux with a clear error', () {
      if (Platform.isWindows) return;

      final launcher = File('${tempDir.path}/win_app.sh')
        ..writeAsStringSync(
          _expandTemplate(
            shTemplate,
            appExe: 'win_app.exe',
            bundleRlocation: '_main/pkg/win_app/win_app',
            targetOs: 'windows',
            targetOsLabel: 'Windows',
          ),
        );

      final ProcessResult result = Process.runSync(
        '/bin/sh',
        [launcher.path],
        includeParentEnvironment: false,
        environment: {'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin'},
      );

      expect(result.exitCode, equals(1));
      expect(result.stdout, isEmpty);
      expect(
        result.stderr.toString().trim(),
        equals(
          Platform.isMacOS
              ? 'cannot run a Windows Flutter app on macOS'
              : 'cannot run a Windows Flutter app on Linux',
        ),
      );
    });

    test('reports missing bundle in runfiles', () {
      if (Platform.isWindows) return;

      final launcher = File('${tempDir.path}/missing.sh')
        ..writeAsStringSync(
          _expandTemplate(
            shTemplate,
            appExe: 'missing',
            bundleRlocation: '_main/pkg/missing/missing',
            targetOs: 'linux',
            targetOsLabel: 'Linux',
          ),
        );

      final ProcessResult result = Process.runSync(
        '/bin/sh',
        [launcher.path],
        includeParentEnvironment: false,
        environment: {'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin'},
      );

      expect(result.exitCode, equals(1));
      expect(
        result.stderr.toString(),
        contains('flutter bundle not found in runfiles:'),
      );
    });
  });

  group('Windows desktop launcher (.bat)', () {
    test(
      'uses pure cmd.exe batch, manifest lookup, arg forwarding, and cross-OS check',
      () {
        expect(batTemplate.contains('bash'), isFalse);
        expect(batTemplate, startsWith('@echo off'));
        expect(
          batTemplate,
          contains('cannot run a @TARGET_OS_LABEL@ Flutter app on Windows>&2'),
        );
        expect(batTemplate, contains('RUNFILES_MANIFEST_FILE'));
        expect(batTemplate, contains(r'"%BUNDLE_DIR%\@APP_EXE@" %*'));
        expect(batTemplate, contains('exit /b %ERRORLEVEL%'));

        final String expandedWin = _expandTemplate(
          batTemplate,
          appExe: 'My App.exe',
          bundleRlocation: '_main/pkg/my_target/My App',
          targetOs: 'windows',
          targetOsLabel: 'Windows',
        );
        expect(expandedWin, contains(r'_main\pkg\my_target\My App\My App.exe'));
        expect(expandedWin, contains(r'_main/pkg/my_target/My\sApp'));
        expect(
          expandedWin,
          contains(r'_main/pkg/my_target/My\sApp/My\sApp.exe'),
        );
        expect(expandedWin, contains(r'"%BUNDLE_DIR%\My App.exe" %*'));

        final String expandedCrossOs = _expandTemplate(
          batTemplate,
          appExe: 'linux_app',
          bundleRlocation: '_main/pkg/linux_app/linux_app',
          targetOs: 'linux',
          targetOsLabel: 'Linux',
        );
        expect(expandedCrossOs, contains('if not "linux"=="windows"'));
        expect(
          expandedCrossOs,
          contains('cannot run a Linux Flutter app on Windows>&2'),
        );
      },
    );
  });
}
