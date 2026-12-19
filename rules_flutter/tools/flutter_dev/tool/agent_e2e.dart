/// Drives a running app the way a coding agent does, through the stock tool's `--machine`
/// protocol and the debug agent (`package:rules_flutter_debug_agent`):
///
///     agent_e2e [--cwd=<project>] [--device=<id> --target=<label>] [--screenshot=<out.png>]
///               [--in-place] [--flutter-version=<ver>] [--boot-ios-simulator]
///               [--ios-simulator-boot=<path>] [-- <command...>]
///
/// Copies the workspace to a temporary directory before editing Dart and `.arb` sources (unless
/// `--in-place` is passed), optionally boots an iOS simulator (`--device=ios-simulator` or
/// `--boot-ios-simulator`), verifies first frame, every `ext.rules_flutter.*` command, Dart edit +
/// hot reload preserving widget state, `.arb` localization edit + hot reload, VM service breakpoint
/// binding to a line, hot restart resetting state, syntax error injection + recovery reload, and
/// clean teardown with zero orphan child processes. Prints a JSON report on stdout and exits 1
/// when a check failed (printing the app log tail on failure).
library;

import 'dart:io';

import 'package:flutter_dev/src/agent_e2e.dart';

Future<void> main(List<String> argv) async {
  exitCode = await runAgentE2eCli(argv);
}
