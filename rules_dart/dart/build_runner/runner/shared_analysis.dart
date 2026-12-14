/// Lets the targets one process builds share what the analyzer computed.
///
/// The pub hub copies this file to `build_runner/lib/analysis.dart` for a lock
/// with a `build_runner` and an `analyzer` it is known to work with
/// (`shares_analysis` in `private/versions.bzl`), and
/// `own_analysis.dart` for every other lock.
library;

import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

// ignore_for_file: implementation_imports
import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/src/analysis_options/analysis_options.dart';
import 'package:analyzer/src/clients/build_resolvers/build_resolvers.dart'
    as analyzer;
import 'package:analyzer/src/dart/analysis/byte_store.dart';
import 'package:analyzer/src/dart/analysis/experiments.dart';
import 'package:build/build.dart';
import 'package:build/experiments.dart';
import 'package:build_runner/src/build/build_step_impl.dart';
import 'package:build_runner/src/build/resolver/analysis_driver.dart'
    show sdkLanguageVersion;
import 'package:build_runner/src/build/resolver/analysis_driver_model.dart';
import 'package:build_runner/src/build/resolver/build_resolver.dart';
import 'package:build_runner/src/build/resolver/build_step_resolver.dart';
import 'package:build_runner/src/build/resolver/resolvers_impl.dart';
import 'package:build_runner/src/logging/build_log.dart';
import 'package:package_config/package_config.dart';
import 'package:pool/pool.dart';
import 'package:pub_semver/pub_semver.dart';

/// The analysis of the targets one process builds.
///
/// Every target has its own analysis driver, as in `build_runner`, over its
/// own files and packages. Behind the drivers is one store of what they parsed
/// and linked. The analyzer keys it by content: the key of a library covers the
/// text of its files, whether each exists, their URIs, language versions and
/// features, and the same of every library below. So a target finds what another
/// one computed where it would compute the same, with two exceptions:
///
/// - The SDK: the keys name its libraries and not what is in them, so each SDK
///   summary has a store of its own.
/// - A library with a `part` whose file is missing: the key covers the parts
///   that are there and not which one is missing. If `a.dart` and `b.dart` are
///   its parts, one of them is missing, and the same declarations move from one
///   to the other, what was computed before the move is used after it, and a
///   builder may order the members as before. Such a library does not compile,
///   and the result is right again once it does. Nothing here can tell: a
///   generated part is missing, too, until its builder has run.
class TargetAnalysis {
  /// Whether targets use what was computed for another one.
  static const isShared = true;

  /// A store keeps what was used last, up to this size.
  static const _maxStoreBytes = 512 << 20;

  /// A workspace has the plain Dart SDK's summary and Flutter's.
  static const _maxStores = 2;

  final _stores = LinkedHashMap<String, _SdkAnalysis>();

  /// The resolvers of a target whose packages are [packages].
  ///
  /// [sdkSummaryDigest] stands for the content of the file [sdkSummary].
  /// Without one, nothing is shared.
  Resolvers resolversFor(
    PackageConfig packages, {
    required String sdkSummary,
    required String? sdkSummaryDigest,
  }) {
    _SdkAnalysis read() => _SdkAnalysis(File(sdkSummary).readAsBytesSync());
    if (sdkSummaryDigest == null || sdkSummaryDigest.isEmpty) {
      return _SharingResolvers(packages, read(), AnalysisDriverModel());
    }
    final key = '$sdkSummary $sdkSummaryDigest';
    final sdk = _stores[key] = _stores.remove(key) ?? read();
    if (_stores.length > _maxStores) _stores.remove(_stores.keys.first);
    return _SharingResolvers(packages, sdk, AnalysisDriverModel());
  }
}

/// One SDK summary, and what was analyzed against it.
class _SdkAnalysis {
  _SdkAnalysis(this.summary);

  final Uint8List summary;
  final ByteStore store = MemoryCachingByteStore(
    NullByteStore(),
    TargetAnalysis._maxStoreBytes,
  );
}

/// `build_runner`'s resolvers, over a driver that uses a given byte store.
///
/// `ResolversImpl` makes the driver itself and takes no store, so [get] repeats
/// what it does, with the same options, packages and warning.
class _SharingResolvers extends ResolversImpl {
  _SharingResolvers(this._packages, this._sdk, this._model)
    : super(packageConfig: _packages, analysisDriverModel: _model);

  final PackageConfig _packages;
  final _SdkAnalysis _sdk;
  final AnalysisDriverModel _model;
  final _driverPool = Pool(1);

  late final _resolver = BuildResolver(_driver(), _driverPool, _model);

  @override
  Future<BuildStepResolver> get(BuildStep buildStep) async =>
      BuildStepResolver(_resolver, buildStep as BuildStepImpl);

  analyzer.AnalysisDriverForPackageBuild _driver() {
    if (sdkLanguageVersion > ExperimentStatus.currentVersion) {
      buildLog.warning(
        'SDK language version $sdkLanguageVersion is newer than `analyzer` '
        'language version ${ExperimentStatus.currentVersion}. '
        'Run `pub upgrade`.',
      );
    }
    final files = _model.filesystem;
    return analyzer.createAnalysisDriver(
      analysisOptions:
          (AnalysisOptionsBuilder()
                ..contextFeatures = FeatureSet.fromEnableFlags2(
                  sdkLanguageVersion: sdkLanguageVersion,
                  flags: enabledExperiments,
                ))
              .build(),
      packages: analyzer.Packages({
        for (final package in _packages.packages)
          package.name: analyzer.Package(
            name: package.name,
            languageVersion: switch (package.languageVersion) {
              null => sdkLanguageVersion,
              final version => Version(version.major, version.minor, 0),
            },
            rootFolder: files.getFolder('/${package.name}'),
            libFolder: files.getFolder('/${package.name}/lib'),
          ),
      }),
      resourceProvider: files,
      fileContentCache: files,
      sdkSummaryBytes: _sdk.summary,
      uriResolvers: [files],
      byteStore: _sdk.store,
    );
  }
}
