// Which library an app's bundle directory holds under each file name, kept
// apart from `hook_runner.dart` (on no package) so that a test checks it.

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
