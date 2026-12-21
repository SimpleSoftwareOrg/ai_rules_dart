/// Initializes a git repository in the staged `e2e/codegen` workspace so the
/// `update_goldens` e2e command reports changed PNGs from `git status`.
library;

import 'dart:io';

Future<void> main() async {
  final workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  if (workspace == null) {
    stderr.writeln(
      'golden_update_git_init: BUILD_WORKSPACE_DIRECTORY is unset',
    );
    exitCode = 1;
    return;
  }
  const commands = <List<String>>[
    ['init', '-q'],
    ['add', '-A'],
    [
      '-c',
      'user.name=e2e',
      '-c',
      'user.email=e2e@localhost',
      '-c',
      'commit.gpgsign=false',
      'commit',
      '-q',
      '-m',
      'Initial commit',
    ],
  ];
  for (final command in commands) {
    final result = await Process.run(
      'git',
      command,
      workingDirectory: workspace,
    );
    if (result.exitCode != 0) {
      stderr.writeln(
        'golden_update_git_init: git ${command.join(' ')} failed '
        '(exit ${result.exitCode}): ${result.stderr}',
      );
      exitCode = result.exitCode;
      return;
    }
  }
}
