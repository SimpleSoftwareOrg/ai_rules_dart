// What an iOS app cannot take from a build hook yet, nor a macOS app built by
// an older rules_flutter, kept apart from `hook_runner.dart` (on
// `package:code_assets` alone) so that a test checks it.

import 'package:code_assets/code_assets.dart';

import 'hook_bundle.dart';

/// The message for libraries a hook built that an Apple app would lose, or
/// null when there are none.
///
/// A manifest with no bundle directory ([bundles] false) is an iOS app's, or
/// a macOS app's built by a rules_flutter older than the one that embeds hook
/// libraries: rules_flutter embeds each library of the closure by its File,
/// which a `dart_code_asset` has and a hook's output directory does not, so a
/// library inside one would be named in the manifest and missing from the
/// app. A macOS app, a test or a Dart executable gives a bundle directory, and
/// the libraries are copied into it. [hookAssets] are the code assets of the
/// closure's hook output directories, not those of a `dart_code_asset`.
String? appleAppHookRefusal({
  required OS targetOS,
  required bool bundles,
  required List<CodeAsset> hookAssets,
}) {
  if (bundles || (targetOS != OS.macOS && targetOS != OS.iOS)) return null;
  final packages = <String, List<String>>{};
  for (final asset in hookAssets) {
    if (asset.linkMode is! DynamicLoadingBundled) continue;
    (packages[packageOfAssetId(asset.id)] ??= []).add(
      asset.file!.pathSegments.last,
    );
  }
  if (packages.isEmpty) return null;
  final os = targetOS == OS.macOS ? 'macOS' : 'iOS';
  final out = StringBuffer();
  for (final MapEntry<String, List<String>> p in packages.entries) {
    out.writeln(
      'The build hook of package:${p.key} built ${p.value.join(', ')} for $os.',
    );
  }
  if (targetOS == OS.macOS) {
    out.writeln(
      'A Flutter macOS app built by this rules_flutter cannot embed a library '
      'a build hook built: it embeds only the libraries of `dart_code_asset` '
      'targets. A newer rules_flutter embeds hook libraries in a macOS app; '
      'update it.',
    );
  } else {
    out.writeln(
      'A Flutter $os app cannot embed a library a build hook built yet: '
      'rules_flutter embeds only the libraries of `dart_code_asset` targets in '
      'an iOS app. Build hooks run for `dart_test`, `dart_binary` and '
      '`flutter_test` on a Mac, and for a macOS app. For an iOS app, give the '
      'package a `dart_code_asset` instead of its hook (an overlay), as '
      'rules_dart does for sqlite3 and webcrypto.',
    );
  }
  return out.toString();
}
