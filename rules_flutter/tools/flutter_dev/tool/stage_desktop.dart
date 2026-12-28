/// Makes the launch folder of `flutter_dev run` for a desktop app on Windows, without the stock tool,
/// and prints its program. CI starts that:
///   bazel run @rules_flutter//tools/flutter_dev:stage_desktop -- PROGRAM PROJECT
library;

import 'dart:io';

import 'package:flutter_dev/src/desktop_launch.dart';

void main(List<String> args) {
  final [String program, String project] = args;
  final String? staged = stageDesktopLaunch(program, project);
  if (staged == null) {
    stderr.writeln('stage_desktop: no launch folder for $program');
    exit(1);
  }
  stdout.writeln(staged);
}
