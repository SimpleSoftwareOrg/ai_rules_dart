/// Verifies built Windows bundles. Windows `.exe` `FILEVERSION` resource
/// embedding awaits #452.
library;

// Diagnostics are printed directly to the Bazel test log.
// ignore_for_file: avoid_print

import 'dart:io';

import 'version_check.dart';

void main() {
  final defaultExe = File(
    resolveRunfile('_main/app_windows/app_windows/app_windows.exe'),
  );
  final overrideExe = File(
    resolveRunfile(
      '_main/app_windows_override/app_windows_override/'
      'app_windows_override.exe',
    ),
  );
  var failed = false;
  for (final exe in [defaultExe, overrideExe]) {
    if (!exe.existsSync() || exe.lengthSync() == 0) {
      stderr.writeln('FAIL: missing or empty Windows executable: ${exe.path}');
      failed = true;
    } else {
      print('OK: ${exe.path} (${exe.lengthSync()} bytes)');
    }
  }
  if (failed) {
    exit(1);
  }
}
