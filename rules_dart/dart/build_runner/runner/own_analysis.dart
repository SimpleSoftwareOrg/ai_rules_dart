/// Gives each target the analysis `build_runner` sets up itself.
///
/// The pub hub copies this file to `build_runner/lib/analysis.dart` for a lock
/// whose `build_runner` or `analyzer` is not one `shared_analysis.dart` is
/// known to work with (`shares_analysis` in `private/versions.bzl`).
library;

import 'dart:typed_data';

import 'package:build/build.dart';
// ignore_for_file: implementation_imports
import 'package:build_runner/src/build/resolver/analysis_driver_model.dart';
import 'package:build_runner/src/build/resolver/resolvers_impl.dart';
import 'package:package_config/package_config.dart';

/// The analysis of the targets one process builds.
class TargetAnalysis {
  /// Whether targets use what was computed for another one. If not, the
  /// analyzer reads the SDK summary from where `build_runner` puts it, not the
  /// one given to [resolversFor], and it compares files by signatures that miss
  /// an edit in a class with a primary const constructor: a target starts over
  /// after one (`mayDeclarePrimaryConst`).
  static const isShared = false;

  /// The resolvers of a target whose packages are [packages].
  Resolvers resolversFor(
    PackageConfig packages, {
    required String sdkSummary,
    required String? sdkSummaryDigest,
    required ({Uint8List bytes, bool asSent}) Function(String path) readSummary,
  }) => ResolversImpl.custom(
    packageConfig: packages,
    analysisDriverModel: AnalysisDriverModel(),
  );
}
