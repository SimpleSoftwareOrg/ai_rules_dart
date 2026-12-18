/// Build helper for `<name>_symbols` on Apple apps when Dart symbols are absent.
library;

import 'dart:io';

/// Prints the missing-symbols diagnostic and exits non-zero.
int run(List<String> args) {
  if (args.length == 2 && args.first == 'fail') {
    stderr.writeln(args[1]);
    return 1;
  }
  stderr.writeln('usage: apple_symbols fail <message>');
  return 2;
}

void main(List<String> args) {
  exitCode = run(args);
}
