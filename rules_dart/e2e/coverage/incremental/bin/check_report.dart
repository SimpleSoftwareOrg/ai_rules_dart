import 'dart:io';

import 'package:coverage_e2e/lcov_check.dart';

/// Runs [checkLcov] against `$BUILD_WORKSPACE_DIRECTORY/bazel-out/_coverage/_coverage_report.dat`.
void main(List<String> args) {
  final String? workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  if (workspace == null || workspace.isEmpty) {
    stderr.writeln('check_report: BUILD_WORKSPACE_DIRECTORY is unset');
    exit(2);
  }
  final LcovExpectation expect;
  try {
    expect = LcovExpectation.parse(args);
  } on FormatException catch (e) {
    stderr.writeln('check_report: ${e.message}');
    exit(2);
  }
  final report = File('$workspace/bazel-out/_coverage/_coverage_report.dat');
  if (!report.existsSync()) {
    stderr.writeln('check_report: no report at ${report.path}');
    exit(1);
  }
  final List<String> failures = checkLcov(report.readAsStringSync(), expect);
  for (final String failure in failures) {
    stderr.writeln('FAIL $failure');
  }
  if (failures.isNotEmpty) exit(1);
  stdout.writeln('check_report: ${expect.file} passed');
}
