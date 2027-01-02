/// Runs the series with the arguments of the command line (see README.md).
library;

import 'dart:io';

import 'launcher.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await SeriesProgram(arguments.first).show(arguments.sublist(1));
}
