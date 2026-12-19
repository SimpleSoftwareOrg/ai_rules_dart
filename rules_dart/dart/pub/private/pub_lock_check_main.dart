/// Entrypoint for the `pub_lock_test` executable.
library;

import 'dart:io';

import 'pub_lock_runner.dart';

void main(List<String> args) {
  final String? configPath =
      Platform.environment['PUB_LOCK_TEST_CONFIG'] ??
      (args.isNotEmpty ? args.first : null);
  if (configPath == null || configPath.isEmpty) {
    stderr.writeln(
      'pub_lock_test: missing PUB_LOCK_TEST_CONFIG environment variable.',
    );
    exit(2);
  }
  exit(runPubLockCheck(configPath));
}
