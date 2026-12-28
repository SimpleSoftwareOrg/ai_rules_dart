import 'dart:io';

import 'package:compare_test_groups/compare_test_groups.dart';

void main(List<String> arguments) {
  exitCode = runCompareTestGroups(
    arguments,
    folder:
        Platform.environment['BUILD_WORKING_DIRECTORY'] ??
        Directory.current.path,
    out: stdout,
  );
}
