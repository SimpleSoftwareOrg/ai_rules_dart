/// Verifies a Linux bundle built with a stale committed registrant still
/// compiles and registers every native plugin in its build graph.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';

void main() {
  final runfiles = Runfiles.create();
  final binaryKey = Platform.environment['APP_BUNDLE_BINARY'];
  final nmKey = Platform.environment['LLVM_NM'];
  final objdumpKey = Platform.environment['LLVM_OBJDUMP'];
  if (binaryKey == null || nmKey == null || objdumpKey == null) {
    stderr.writeln('Missing APP_BUNDLE_BINARY, LLVM_NM, or LLVM_OBJDUMP env');
    exit(1);
  }

  final binaryPath = runfiles.rlocation(binaryKey);
  final nmPath = runfiles.rlocation(nmKey);
  final objdumpPath = runfiles.rlocation(objdumpKey);

  final binaryFile = File(binaryPath);
  if (!binaryFile.existsSync()) {
    stderr.writeln('Runner binary not found at $binaryPath');
    exit(1);
  }

  final nmResult = Process.runSync(nmPath, ['--defined-only', binaryPath]);
  if (nmResult.exitCode != 0) {
    stderr.writeln('llvm-nm failed (${nmResult.exitCode}): ${nmResult.stderr}');
    exit(1);
  }

  const expectedSymbol = 'linux_greeting_plugin_register_with_registrar';
  final symbols = nmResult.stdout as String;
  if (!symbols.contains(expectedSymbol)) {
    stderr.writeln('FAIL: $binaryPath does not define $expectedSymbol');
    exit(1);
  }

  // Also verify fl_register_plugins itself calls the plugin registrar:
  // compiling the plugin source defines the symbol in the binary even when a
  // stale registrant omits the call from fl_register_plugins.
  final objdumpResult = Process.runSync(objdumpPath, [
    '-d',
    '--demangle',
    binaryPath,
  ]);
  if (objdumpResult.exitCode != 0) {
    stderr.writeln(
      'llvm-objdump failed (${objdumpResult.exitCode}): '
      '${objdumpResult.stderr}',
    );
    exit(1);
  }

  final disasm = objdumpResult.stdout as String;
  final headerMatch = RegExp(
    r'^[0-9a-fA-F]+ <fl_register_plugins\([^>]*\)>:',
    multiLine: true,
  ).firstMatch(disasm);
  if (headerMatch == null) {
    stderr.writeln('FAIL: fl_register_plugins not found in $binaryPath');
    exit(1);
  }
  final start = headerMatch.start;
  final nextBlank = disasm.indexOf('\n\n', start);
  final body = nextBlank < 0
      ? disasm.substring(start)
      : disasm.substring(start, nextBlank);
  if (!body.contains(expectedSymbol)) {
    stderr.writeln(
      'FAIL: fl_register_plugins in $binaryPath does not call '
      '$expectedSymbol:\n$body',
    );
    exit(1);
  }

  stdout.writeln(
    'OK: $binaryPath defines and registers $expectedSymbol in '
    'fl_register_plugins',
  );
}
