/// A library that lives in another package: `//packages/counter_lib` for
/// Bazel, a path dependency for the stock tool.
library;

import 'package:flutter/services.dart';

/// The flavor and the version, as this package reads them.
String libEnv() => '$appFlavor/$appBuildName/$appBuildNumber';

/// The marker a hot reload changes; the app prints it on every build.
String libMark() => 'lib0';

/// Formats the counter value.
String describeCount(int count) {
  final String mark = libMark();
  return 'count $count ($mark)';
}
