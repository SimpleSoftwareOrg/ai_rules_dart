/// Verifies Linux desktop bundle targets expose working `bazel run` launchers.
library;

import 'dart:io';

void main() {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  if (testSrcDir == null || testWorkspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }

  final root = '$testSrcDir/$testWorkspace';
  final expectedLaunchers = <String>[
    '$root/app.sh',
    '$root/app_bazel_runner.sh',
    '$root/run_smoke_app.sh',
  ];
  for (final path in expectedLaunchers) {
    if (!File(path).existsSync()) {
      stderr.writeln('FAIL: expected launcher not found at $path');
      exit(1);
    }
  }

  // Verify `Smoke App` exists at run_smoke_app/Smoke App/Smoke App (spaces in
  // app_name and app_name != target name).
  final binaryPath = '$root/run_smoke_app/Smoke App/Smoke App';
  if (!File(binaryPath).existsSync()) {
    stderr.writeln('FAIL: expected bundle binary at $binaryPath');
    exit(1);
  }

  final smokeLauncher = '$root/run_smoke_app.sh';
  final result = Process.runSync('/bin/sh', [
    smokeLauncher,
    '--cli-arg',
    'two words',
    '--exit-code=5',
  ]);
  if (result.exitCode != 5) {
    stderr.writeln(
      'FAIL: expected exit code 5 from $smokeLauncher, got ${result.exitCode}\n'
      'stdout: ${result.stdout}\nstderr: ${result.stderr}',
    );
    exit(1);
  }
  final out = result.stdout.toString();
  if (!out.contains('ARG[1]=--cli-arg\n') ||
      !out.contains('ARG[2]=two words\n')) {
    stderr.writeln('FAIL: unexpected stdout from $smokeLauncher:\n$out');
    exit(1);
  }

  // Also test resolving the bundle through TEST_SRCDIR alone.
  final fallbackResult = Process.runSync(
    '/bin/sh',
    [smokeLauncher, '--fallback'],
    includeParentEnvironment: false,
    environment: {
      'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      'TEST_SRCDIR': testSrcDir,
    },
  );
  if (fallbackResult.exitCode != 0 ||
      !fallbackResult.stdout.toString().contains('ARG[1]=--fallback\n')) {
    stderr.writeln(
      'FAIL: TEST_SRCDIR fallback failed (${fallbackResult.exitCode}):\n'
      '${fallbackResult.stdout}\n${fallbackResult.stderr}',
    );
    exit(1);
  }

  stdout.writeln('OK: Linux desktop bundle launchers verified');
}
