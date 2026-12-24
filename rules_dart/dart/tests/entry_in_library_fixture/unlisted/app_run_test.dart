// Runs the programs whose `main` lies in `lib/` and is listed by no library:
// an executable, and a kernel on this VM.
import 'dart:io';

import 'package:runfiles/runfiles.dart';

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final String exe = runfiles.rlocation(args[0]);
  final String dill = runfiles.rlocation(args[1]);
  for (final (String program, List<String> arguments) in [
    (exe, <String>[]),
    (Platform.resolvedExecutable, [dill]),
  ]) {
    final ProcessResult result = Process.runSync(program, arguments);
    if (result.exitCode != 0 ||
        (result.stdout as String).trim() != 'from words') {
      throw StateError(
        '$program $arguments exited ${result.exitCode}: '
        '${result.stdout}${result.stderr}',
      );
    }
  }
}
