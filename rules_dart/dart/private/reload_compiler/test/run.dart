/// Runs the series with the arguments of the command line (see README.md).
library;

import 'dart:io';

import 'launcher.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await SeriesProgram(arguments.first).show([
    for (final argument in arguments.skip(1))
      // The packages lie beside a file that Bazel can name.
      argument.startsWith('--packages-at=')
          ? '--packages=${SeriesProgram.folder(argument.split('=').last)}'
          : argument,
  ]);
}
