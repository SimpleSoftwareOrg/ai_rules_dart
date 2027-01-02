/// The same debug session with the stock compile server and with the rules' reload compiler: what
/// the app shows and what the debugger evaluates must be alike after each edit.
///
///     reload_session --cwd=<e2e/stock_dev_loop> --device=<id> --target=<label> [--flutter-dev=...]
///                    [--flutter=<path>] [the other options of agent_e2e]
///
/// Exits 1 when they differ or a step did not do what it says; the JSON on stdout has both answers
/// to each reload.
library;

import 'dart:io';

import 'package:flutter_dev/src/agent_e2e.dart';
import 'package:flutter_dev/src/reload_session.dart';

Future<void> main(List<String> argv) async {
  final AgentE2eOptions options;
  try {
    options = AgentE2eOptions.parse(
      argv,
      environment: Platform.environment,
      currentDirectory: Directory.current.path,
    );
  } on FormatException catch (e) {
    stderr.writeln('usage error: ${e.message}');
    exitCode = 64;
    return;
  }
  exitCode = await runReloadSession(
    options,
    environment: Platform.environment,
    out: stdout,
    err: stderr,
  );
}
