// Which library an app's bundle directory holds under each file name, and
// which code assets an app can load at all, kept apart from
// `hook_runner.dart` (on `package:code_assets` alone) so that a test checks
// it.

import 'dart:convert';

import 'package:code_assets/code_assets.dart';

/// The libraries copied into one bundle directory, by their name there.
///
/// An app loads a bundled library by its file name, so two different files
/// under one name cannot both ship: the second would silently lose. A file
/// named again (one library with two asset ids) is the same library.
class BundledNames {
  final Map<String, ({String path, String id})> _byName = {};

  /// Records the library at [path], code asset [id], as bundled under [name].
  ///
  /// Returns null when the name is new, or holds this same file already;
  /// otherwise the error, naming both packages.
  String? add(String name, String path, String id) {
    final ({String path, String id})? previous = _byName[name];
    if (previous == null) {
      _byName[name] = (path: path, id: id);
      return null;
    }
    if (previous.path == path) return null;
    return 'Two code assets would both be bundled as $name:\n'
        '  ${previous.id} (package:${packageOfAssetId(previous.id)}): '
        '${previous.path}\n'
        '  $id (package:${packageOfAssetId(id)}): $path\n'
        'An app loads a bundled library by its file name, so only one of them '
        'can ship. Rename the library of one of these packages.\n';
  }
}

/// The package of a code asset id (`package:<name>/<path>`), or the id itself.
String packageOfAssetId(String id) {
  final Match? m = RegExp('^package:([^/]+)/').firstMatch(id);
  return m == null ? id : m.group(1)!;
}

/// The name a bundled library [fileName] takes in an app's bundle: the file
/// name (under [libDir]) for most styles, and for an Apple framework
/// (`framework`) the framework, `<name>.framework`, which two different file
/// names can share (`libfoo.dylib`, `foo.dylib`).
String bundledName(
  String fileName, {
  required String style,
  required String libDir,
}) {
  if (style == 'framework') return '${frameworkName(fileName)}.framework';
  return libDir.isEmpty ? fileName : '$libDir/$fileName';
}

/// The framework an Apple app wraps a bundled library in, as flutter_tools
/// names it (`frameworkUri`): `.dylib` and a leading `lib` dropped, then only
/// `[A-Za-z0-9_-]` kept.
String frameworkName(String fileName) {
  var name = fileName;
  if (name.endsWith('.dylib')) {
    name = name.substring(0, name.length - '.dylib'.length);
    if (name.startsWith('lib')) name = name.substring(3);
  }
  return name.replaceAll(RegExp('[^A-Za-z0-9_-]'), '');
}

/// The message for a code asset no app can load, or null.
///
/// An app loads a dynamic library: one it bundles, one of the system, or
/// symbols already in its process or executable. A static library would have
/// to be linked into the app's own binary, which neither `dart build` for a
/// Dart executable nor these rules do.
String? unsupportedLinkMode(CodeAsset asset) {
  switch (asset.linkMode) {
    case DynamicLoadingBundled():
    case DynamicLoadingSystem():
    case LookupInExecutable():
    case LookupInProcess():
      return null;
    default:
      final String file = asset.file?.pathSegments.last ?? asset.id;
      final mode = asset.linkMode is StaticLinking
          ? 'a static library'
          : 'link mode ${asset.linkMode}';
      return 'The build hook of package:${packageOfAssetId(asset.id)} gave '
          'code asset "${asset.id}" ($file) as $mode, which an app cannot '
          'load: rules_dart and rules_flutter bundle only dynamic libraries. '
          'Build it as a dynamic library (`DynamicLoadingBundled`), for '
          'example with the `linkModePreference` the hook input gives.\n';
  }
}

Map<Object?, Object?> _nativeAssetsMap(String rawJson) {
  final Object? root = jsonDecode(rawJson);
  if (root is Map<Object?, Object?>) {
    final Object? assets = root['native-assets'];
    if (assets is Map<Object?, Object?>) {
      return assets;
    }
  }
  return const <Object?, Object?>{};
}

/// Returns an error message when [finalJson] contains a native-asset entry
/// absent from or different from [preLinkJson], or null when every final entry
/// matches the pre-link manifest embedded in the kernel.
///
/// Entries present only in [preLinkJson] are allowed because a link hook may
/// drop unused code assets.
String? preLinkManifestMismatch(String preLinkJson, String finalJson) {
  final Map<Object?, Object?> preAssets = _nativeAssetsMap(preLinkJson);
  final Map<Object?, Object?> finalAssets = _nativeAssetsMap(finalJson);
  final mismatches = <String>[];
  final targets = <String>[
    for (final Object? k in finalAssets.keys)
      if (k is String) k,
  ]..sort();
  for (final target in targets) {
    final Object? finalEntry = finalAssets[target];
    if (finalEntry is! Map<Object?, Object?>) continue;
    final Object? preEntry = preAssets[target];
    final Map<Object?, Object?> preTarget = preEntry is Map<Object?, Object?>
        ? preEntry
        : const <Object?, Object?>{};
    final ids = <String>[
      for (final Object? k in finalEntry.keys)
        if (k is String) k,
    ]..sort();
    for (final id in ids) {
      final String finalPath = jsonEncode(finalEntry[id]);
      if (!preTarget.containsKey(id)) {
        mismatches.add(
          '  $id ($target): missing from pre-link manifest, '
          'final manifest has $finalPath',
        );
        continue;
      }
      final String prePath = jsonEncode(preTarget[id]);
      if (prePath != finalPath) {
        mismatches.add(
          '  $id ($target): pre-link manifest has $prePath, '
          'final manifest has $finalPath',
        );
      }
    }
  }
  if (mismatches.isEmpty) return null;
  final out = StringBuffer()
    ..writeln(
      'Link hooks changed the native-assets mapping after the kernel '
      'compile:',
    );
  mismatches.forEach(out.writeln);
  out.writeln(
    'On Flutter lines before 3.50, the engine resolves @Native assets '
    'through the mapping embedded in the kernel before link hooks run '
    '(because link hooks read --recorded-uses from the kernel compile). '
    'Keep the same asset id, link mode, and output file name in '
    'hook/link.dart, or upgrade to Flutter 3.50+.',
  );
  return out.toString();
}
