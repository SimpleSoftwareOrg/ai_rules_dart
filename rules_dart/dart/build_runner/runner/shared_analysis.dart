/// Lets the targets one process builds share what the analyzer computed.
///
/// The pub hub copies this file to `build_runner/lib/analysis.dart` for a lock
/// with a `build_runner` and an `analyzer` it is known to work with
/// (`shares_analysis` in `private/versions.bzl`), and
/// `own_analysis.dart` for every other lock.
library;

import 'dart:collection';
import 'dart:typed_data';

// ignore_for_file: implementation_imports
import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/src/analysis_options/analysis_options.dart';
import 'package:analyzer/src/clients/build_resolvers/build_resolvers.dart'
    as analyzer;
import 'package:analyzer/src/dart/analysis/analysis_options_map.dart';
import 'package:analyzer/src/dart/analysis/byte_store.dart';
import 'package:analyzer/src/dart/analysis/driver.dart';
import 'package:analyzer/src/dart/analysis/experiments.dart';
import 'package:analyzer/src/dart/analysis/performance_logger.dart';
import 'package:analyzer/src/generated/source.dart';
import 'package:analyzer/src/summary/package_bundle_reader.dart';
import 'package:analyzer/src/summary/summary_sdk.dart';
import 'package:analyzer/src/summary2/package_bundle_format.dart';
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

import 'api_signatures.dart';

/// The analysis of the targets one process builds.
///
/// Every target has its own analysis driver, as in `build_runner`, over its
/// own files and packages. Behind the drivers is one store of what they parsed
/// and linked. The analyzer keys it by content: the key of a library covers the
/// text of its files, whether each exists, their URIs, language versions and
/// features, and the same of every library below. For the text it takes the
/// analyzer's API signature with what `api_signatures.dart` adds. So a target
/// finds what another one computed where it would compute the same, with two
/// exceptions:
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
  /// [sdkSummaryDigest] stands for the content of the file [sdkSummary], which
  /// [readSummary] reads. Without a digest, or when the file was saved after
  /// Bazel looked at it, nothing is shared.
  Resolvers resolversFor(
    PackageConfig packages, {
    required String sdkSummary,
    required String? sdkSummaryDigest,
    required ({Uint8List bytes, bool asSent}) Function(String path) readSummary,
  }) {
    final key = '$sdkSummary $sdkSummaryDigest';
    _SdkAnalysis? sdk = _stores.remove(key);
    var keeps = true;
    if (sdk == null) {
      final (:Uint8List bytes, :bool asSent) = readSummary(sdkSummary);
      sdk = _SdkAnalysis(bytes);
      keeps = asSent && (sdkSummaryDigest ?? '').isNotEmpty;
    }
    if (keeps) _stores[key] = sdk;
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
/// what it does, with the same options, packages and warning, and what the
/// analyzer's `createAnalysisDriver` does for it.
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
    final sdkBundle = PackageBundleReader(_sdk.summary);
    final sdk = SummaryBasedDartSdk.forBundle(sdkBundle);
    final signatures = CompleteSignatures(files);
    final logger = PerformanceLog(null);
    final scheduler = AnalysisDriverScheduler(
      logger,
      shouldDiscardMemoryExpensiveDataOnIdle: true,
    );
    scheduler.events.drain<void>().ignore();
    final driver = AnalysisDriver(
      scheduler: scheduler,
      logger: logger,
      resourceProvider: files,
      byteStore: _SignedStore(_sdk.store, signatures),
      sourceFactory: SourceFactory([DartUriResolver(sdk), files]),
      analysisOptionsMap: AnalysisOptionsMap.forSharedOptions(
        (AnalysisOptionsBuilder()
              ..contextFeatures = FeatureSet.fromEnableFlags2(
                sdkLanguageVersion: sdkLanguageVersion,
                flags: enabledExperiments,
              ))
            .build(),
      ),
      fileContentCache: signatures.contents,
      unlinkedUnitStore: signatures.units,
      externalSummaries: SummaryDataStore()..addBundle('', sdkBundle),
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
      withFineDependencies: false,
      shouldReportInconsistentAnalysisException: false,
    );
    scheduler.start();
    return _Driver(driver, sdk.libraryUris);
  }
}

/// A driver as the analyzer's `createAnalysisDriver` gives it, which takes no
/// store of parsed units and so none with other signatures.
class _Driver implements analyzer.AnalysisDriverForPackageBuild {
  _Driver(this._driver, this.sdkLibraryUris);

  final AnalysisDriver _driver;

  @override
  final List<Uri> sdkLibraryUris;

  @override
  AnalysisSession get currentSession => _driver.currentSession;

  @override
  Future<void> applyPendingFileChanges() => _driver.applyPendingFileChanges();

  @override
  void changeFile(String path) => _driver.changeFile(path);

  @override
  void discardMemoryExpensiveData() => _driver.discardMemoryExpensiveData();

  @override
  bool isUriOfExistingFile(Uri uri) =>
      _driver.sourceFactory.forUri2(uri)?.exists() ?? false;
}

/// The store of every target, given each file one of them parses with the
/// signature of [CompleteSignatures].
class _SignedStore implements ByteStore {
  _SignedStore(this._shared, this._signatures);

  final ByteStore _shared;
  final CompleteSignatures _signatures;

  @override
  Uint8List? get(String key) => _shared.get(key);

  @override
  Uint8List putGet(String key, Uint8List bytes) {
    if (key.endsWith('.unlinked2')) _signatures.complete(key, bytes);
    return _shared.putGet(key, bytes);
  }

  @override
  void release(Iterable<String> keys) => _shared.release(keys);
}
