/// Finds the stock `flutter` tool and checks that it is the version the rules compile with.
library;

import 'dart:io';

import 'package:flutter_dev/src/options.dart';
import 'package:rules_flutter_stock_flutter/stock_flutter.dart' as shared;

export 'package:rules_flutter_stock_flutter/stock_flutter.dart'
    show
        StockFlutterSource,
        fetchFlutterCommand,
        hasAnyStockFlutterCandidate,
        shimConfigName;

/// The real SDK an IDE shim names, when [self] is a shim's `bin/flutter`.
String? shimRoot(String self) => shared.shimSdkRoot(self);

/// A stock Flutter SDK.
class StockTool {
  /// The SDK at [root], optionally recording how it was discovered.
  StockTool(
    this.root, {
    this.source = shared.StockFlutterSource.flag,
    bool? isWindows,
  }) : _isWindows = isWindows;

  /// Finds the SDK in lookup order: [flag] (`--bazel-flutter`), IDE shim,
  /// `FLUTTER_ROOT`, `flutter` on `PATH` (matching [wantedVersion] when set),
  /// then the unpacked cache under `$XDG_CACHE_HOME/rules_flutter/sdk/<version>`.
  factory StockTool.find({
    required String self,
    required Map<String, String> environment,
    String? flag,
    String? wantedVersion,
    bool allowMismatch = false,
    bool? isWindows,
    bool? isMacOS,
  }) {
    try {
      final shared.ResolvedStockFlutter resolved = shared.findStockFlutter(
        self: self,
        environment: environment,
        flag: flag,
        wantedVersion: wantedVersion,
        allowMismatch: allowMismatch,
        isWindows: isWindows,
        isMacOS: isMacOS,
      );
      return StockTool(
        resolved.root,
        source: resolved.source,
        isWindows: resolved.isWindows,
      );
    } on shared.StockFlutterException catch (e) {
      throw UsageException(e.message);
    }
  }

  /// The root of the SDK.
  final String root;

  /// How this SDK was found.
  final shared.StockFlutterSource source;

  final bool? _isWindows;

  /// The `flutter` executable.
  String get executable =>
      shared.sdkExecutablePath(root, isWindows: _isWindows);

  /// The SDK's version, from the file the tool writes on its first run, or null when it has not
  /// run yet.
  String? get version => shared.readSdkVersion(root);

  /// Fails unless the SDK is [wanted], the version of the rules' toolchain: the stock tool
  /// recompiles the app with its own frontend server and `dart:ui`, and those must match the
  /// engine Bazel put in the app.
  void checkVersion(String? wanted, {required bool allowMismatch}) {
    final String? have = version;
    if (wanted == null || have == wanted) return;
    final message =
        'the stock flutter in $root is ${have ?? 'of unknown version'}, '
        'and the rules build with Flutter $wanted.';
    if (allowMismatch) {
      stderr.writeln('flutter_dev: warning: $message');
      return;
    }
    throw UsageException(
      '$message Fetch the pinned SDK with:\n'
      '  ${shared.fetchFlutterCommand}\n'
      'Or install Flutter $wanted and pass --bazel-flutter=<its bin/flutter>, '
      'or run anyway with --bazel-allow-version-mismatch.',
    );
  }
}
