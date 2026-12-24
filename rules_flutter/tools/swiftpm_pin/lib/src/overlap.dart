/// Hybrid overlap detection between `swiftpm_model.json` and an adjacent `apple_model.json`.
///
/// Mirrors `flutter/private/swiftpm_model/overlap.bzl`: normalizes git repository URLs, maps
/// known CocoaPods pods whose podspecs use `http` tarballs or different repository URLs via
/// [knownSdkAliases], and records pods that could not be compared in `overlap_unchecked`.
library;

/// Canonical mapping from lower-case SwiftPM package identity to CocoaPods pod name(s) for the
/// same upstream SDK when CocoaPods uses an `http` archive or a repository URL that differs from
/// SwiftPM's `source.url`.
///
/// Only entries where both sides genuinely refer to the same upstream SDK belong here. Pod lists
/// are sorted so `sdk_aliases` in `swiftpm_model.json` is canonical.
const Map<String, List<String>> knownSdkAliases = <String, List<String>>{
  // Abseil C++ xcframework (`google/abseil-cpp-binary`) vs CocoaPods `abseil` (`abseil/abseil-cpp`).
  'abseil-cpp-binary': <String>['abseil'],
  // BoringSSL SwiftPM repo vs CocoaPods `BoringSSL-GRPC`.
  'boringssl-swiftpm': <String>['BoringSSL-GRPC'],
  // Google Ads On-Device Conversion vs CocoaPods `http` tarball pod.
  'google-ads-on-device-conversion-ios-sdk': <String>[
    'GoogleAdsOnDeviceConversion',
  ],
  // Google Maps iOS Utils (e.g. if a podspec uses an `http` archive or different source).
  'google-maps-ios-utils': <String>['Google-Maps-iOS-Utils'],
  // GoogleAppMeasurement SwiftPM wrapper vs CocoaPods `http` tarball pod.
  'googleappmeasurement': <String>['GoogleAppMeasurement'],
  // gRPC + BoringSSL binary xcframeworks (`google/grpc-binary`) vs CocoaPods C++/BoringSSL pods.
  'grpc-binary': <String>['BoringSSL-GRPC', 'gRPC-C++', 'gRPC-Core'],
  // Google Maps iOS SDK (`googlemaps/ios-maps-sdk`) vs CocoaPods `http` tarball `GoogleMaps`.
  'ios-maps-sdk': <String>['GoogleMaps'],
  // Firebase's SwiftPM fork (`firebase/leveldb`) vs CocoaPods `leveldb-library` (`google/leveldb`).
  'leveldb': <String>['leveldb-library'],
  // Firebase's SwiftPM fork (`firebase/nanopb`) vs CocoaPods `nanopb` (`nanopb/nanopb`).
  'nanopb': <String>['nanopb'],
  // Stripe iOS SwiftPM repo (`stripe/stripe-ios-spm`) vs CocoaPods pods (`stripe/stripe-ios`).
  'stripe-ios-spm': <String>[
    'Stripe',
    'Stripe3DS2',
    'StripeApplePay',
    'StripeCore',
    'StripeFinancialConnections',
    'StripePaymentSheet',
    'StripePayments',
    'StripePaymentsUI',
    'StripeUICore',
  ],
};

/// Returns the `sdk_aliases` entries for the [packageIdentities] present in `swiftpm_model.json`.
///
/// Only identities present in the model are included because `validate.bzl` requires every key in
/// `sdk_aliases` to exist in `packages`.
Map<String, List<String>> sdkAliasesFor(Iterable<String> packageIdentities) {
  final List<String> sorted = packageIdentities.toList()..sort();
  return <String, List<String>>{
    for (final String identity in sorted)
      if (knownSdkAliases.containsKey(identity))
        identity: <String>[...knownSdkAliases[identity]!],
  };
}

/// Reduces a repository URL to its normalized identity: lower-case host and path, no scheme, no
/// `.git`, and no trailing `/`.
///
/// Returns `null` when [url] is not a string with both a host and a path. Matches `source_key` in
/// `flutter/private/swiftpm_model/overlap.bzl`.
String? sourceKey(Object? url) {
  if (url is! String) return null;
  String key = url.trim().toLowerCase();
  final int schemeEnd = key.indexOf('://');
  if (schemeEnd >= 0) {
    key = key.substring(schemeEnd + 3);
  } else {
    // scp-like: `git@github.com:owner/repo.git`
    final String head = key.split('/').first;
    if (head.contains('@') && head.contains(':')) {
      key = key.replaceFirst(':', '/');
    }
  }
  final String hostPart = key.split('/').first;
  final int at = hostPart.indexOf('@');
  if (at >= 0) {
    key = key.substring(at + 1);
  }
  key = _stripTrailingSlashes(key);
  if (key.endsWith('.git')) {
    key = _stripTrailingSlashes(key.substring(0, key.length - 4));
  }
  if (!key.contains('/')) return null;
  return key;
}

String _stripTrailingSlashes(String value) {
  int end = value.length;
  while (end > 0 && value.codeUnitAt(end - 1) == 0x2F) {
    end--;
  }
  return value.substring(0, end);
}

List<String> _dependencies(Object? pod) {
  final Object? dependencies = pod is Map ? pod['dependencies'] : null;
  return [
    if (dependencies is List) ...dependencies.whereType<String>(),
  ];
}

/// The pods [names] and every pod under them in the dependency graph.
Set<String> _reached(Map<String, Object?> pods, Iterable<String> names) {
  final seen = <String>{};
  final todo = <String>[...names];
  while (todo.isNotEmpty) {
    final String name = todo.removeLast();
    if (!pods.containsKey(name) || !seen.add(name)) continue;
    todo.addAll(_dependencies(pods[name]));
  }
  return seen;
}

Map<String, Object?> _podsOf(Map<String, Object?> appleModel) =>
    switch (appleModel['pods']) {
      final Map<String, Object?> pods => pods,
      _ => const {},
    };

/// [appleModel] without the pods that are there only for [plugins]. Mirrors `without_plugin_pods` in
/// `overlap.bzl`.
Map<String, Object?> withoutPluginPods(
  Map<String, Object?> appleModel,
  Iterable<String> plugins,
) {
  final Map<String, Object?> pods = _podsOf(appleModel);
  final Set<String> dropped = _reached(pods, plugins);
  if (dropped.isEmpty) return appleModel;
  final Set<String> kept = _reached(
    pods,
    pods.keys.where((name) => !dropped.contains(name)),
  );
  return {
    ...appleModel,
    'pods': {
      for (final MapEntry<String, Object?> e in pods.entries)
        if (kept.contains(e.key)) e.key: e.value,
    },
  };
}

/// What needs [pod]: the plugins of [appleModel] that reach it, or the app's Podfile.
String _neededBy(Map<String, Object?> appleModel, String pod) {
  final Map<String, Object?> pods = _podsOf(appleModel);
  final Object? packages = appleModel['pub_packages'];
  final List<String> plugins = [
    if (packages is Map)
      for (final String name in packages.keys.whereType<String>())
        if (pods.containsKey(name) && _reached(pods, [name]).contains(pod))
          '`$name`',
  ]..sort();
  return plugins.isEmpty ? "the app's Podfile" : plugins.join(', ');
}

/// Finds duplicate SDKs across SwiftPM [packages] (with [sdkAliases]) and [appleModel]'s `pods`.
///
/// Returns `errors` (one message per overlap, naming both entries, their files, the key/alias and
/// the fix) and `unchecked` (sorted list of pods in [appleModel] without a git source, path source,
/// or matching `sdk_aliases` entry). Matches `find_overlaps` in `overlap.bzl`.
({List<String> errors, List<String> unchecked}) findOverlaps({
  required Map<String, Object?> packages,
  required Map<String, List<String>> sdkAliases,
  required Map<String, Object?> appleModel,
  String swiftpmFile = 'swiftpm_model.json',
  String appleFile = 'apple_model.json',
}) {
  final byKey = <String, List<String>>{};
  for (final MapEntry<String, Object?> entry in packages.entries) {
    final Object? pkg = entry.value;
    final Object? source = pkg is Map ? pkg['source'] : null;
    final String? key = sourceKey(source is Map ? source['url'] : null);
    if (key != null) {
      byKey.putIfAbsent(key, () => <String>[]).add(entry.key);
    }
  }

  final aliased = <String, List<String>>{};
  for (final MapEntry<String, List<String>> entry in sdkAliases.entries) {
    for (final String pod in entry.value) {
      aliased.putIfAbsent(pod, () => <String>[]).add(entry.key);
    }
  }

  final Map<String, Object?> pods = _podsOf(appleModel);
  final List<String> podNames = pods.keys.toList()..sort();

  final errors = <String>[];
  final unchecked = <String>[];
  for (final podName in podNames) {
    final Object? rawPod = pods[podName];
    final Object? rawSource = rawPod is Map ? rawPod['source'] : null;
    final Map<String, Object?> source = rawSource is Map<String, Object?>
        ? rawSource
        : const <String, Object?>{};
    var identities = <String>[];
    var how = '';
    final String? key = sourceKey(source['git']);
    if (key != null) {
      identities = byKey[key] ?? const <String>[];
      how = 'the same source `$key`';
    }
    if (identities.isEmpty && aliased.containsKey(podName)) {
      identities = <String>[
        for (final String identity in aliased[podName]!)
          if (packages.containsKey(identity)) identity,
      ];
      how = '`sdk_aliases` of $swiftpmFile';
    }
    if (identities.isEmpty &&
        key == null &&
        !aliased.containsKey(podName) &&
        !source.containsKey('path')) {
      unchecked.add(podName);
    }
    for (final identity in identities) {
      errors.add(
        'one SDK is linked through both models: pod `$podName` of $appleFile and package '
        '`$identity` of $swiftpmFile ($how). Two copies of it would be linked into the app. '
        'The pod is needed by ${_neededBy(appleModel, podName)}. '
        'Fix, one of: move what needs the pod to a version that has a `Package.swift`, then '
        '`bazel run //:apple_pin` and `bazel run //:swiftpm_pin`; or take every plugin from '
        'CocoaPods until there is one: set `enable-swift-package-manager: false` under '
        '`flutter: config:` in pubspec.yaml, take `swiftpm_model` out of `flutter.pub` and '
        '`apple_model.pin`, delete $swiftpmFile, run `flutter pub get` and `bazel run //:apple_pin`.',
      );
    }
  }
  return (errors: errors, unchecked: unchecked..sort());
}

/// Returns a concise warning when [unchecked] is non-empty, or `null` when every pod was checked.
String? uncheckedOverlapWarning(
  List<String> unchecked, {
  String appleFile = 'apple_model.json',
}) {
  if (unchecked.isEmpty) return null;
  return 'WARNING: overlap detection with $appleFile is best-effort and did not check pod(s) '
      '${unchecked.join(', ')} (no git source or `sdk_aliases` entry). An SDK must come from '
      'exactly one model.';
}
