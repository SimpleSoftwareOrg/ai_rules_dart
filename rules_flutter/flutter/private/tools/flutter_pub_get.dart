/// Runs `flutter pub get` from a pre-existing stock Flutter SDK for `android_pin`.
///
/// Shares [runFlutterPubGet] with `apple_pin` and `swiftpm_pin`. Never starts a
/// download itself; without a fitting SDK it exits 1 naming
/// `bazel run @rules_flutter//flutter:flutter -- --version`.
library;

import 'dart:io';

import 'package:rules_flutter_stock_flutter/stock_flutter.dart';

Future<void> main(List<String> args) async {
  String? appDir;
  String? cliInfoPath;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--app-dir':
        appDir = args[++i];
      case '--cli-info':
        cliInfoPath = args[++i];
      default:
        stderr.writeln('android_pin: unknown helper argument ${args[i]}');
        exit(2);
    }
  }
  if (appDir == null || appDir.isEmpty) {
    stderr.writeln('android_pin: --app-dir is required');
    exit(2);
  }
  CliSdkInfo? info;
  if (cliInfoPath != null && cliInfoPath.isNotEmpty) {
    info = CliSdkInfo.fromJson(File(cliInfoPath).readAsStringSync());
  }
  try {
    await runFlutterPubGet(
      toolName: 'android_pin',
      appDir: appDir,
      self: Platform.resolvedExecutable,
      environment: Platform.environment,
      wantedVersion: info?.version,
      localPath: info?.localPath,
      workspaceDir: Platform.environment['BUILD_WORKSPACE_DIRECTORY'],
    );
  } on StockFlutterException catch (e) {
    stderr.writeln('android_pin: ${e.message}');
    exit(1);
  }
}
