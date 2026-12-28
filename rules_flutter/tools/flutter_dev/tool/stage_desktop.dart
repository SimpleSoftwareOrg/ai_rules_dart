/// Makes the launch folder of `flutter_dev run` for a debug desktop app, without the stock tool, and
/// prints its program. CI starts that on Windows:
///   bazel run @rules_flutter//tools/flutter_dev:stage_desktop -- PROGRAM PROJECT
library;

import 'dart:io';

import 'package:flutter_dev/src/desktop_launch.dart';
import 'package:path/path.dart' as p;

void main(List<String> args) {
  final [String program, String project] = args;
  // The app's own kernel: this is about the folder, not about what the seed changes in it.
  final String seed = p.join(
    p.dirname(program),
    'data',
    'flutter_assets',
    'kernel_blob.bin',
  );
  final String? staged = stageDesktopLaunch(program, project, seed: seed);
  if (staged == null) {
    stderr.writeln('stage_desktop: $program is not the program of a debug app');
    exit(1);
  }
  stdout.writeln(staged);
}
