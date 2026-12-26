// Resolves file paths to canonical `Uri`s across requests of a
// module-compiler worker (`_fileUri` in `module_compiler.dart`).
//
// Each `Uri` created here keeps its computed text and hash code on the
// instance, so reusing the same `Uri` across requests avoids reparsing the
// path, recomputing its text and hash code in sets and maps, and comparing
// equal URIs character by character.

/// Maps input paths to canonical file [Uri]s while [Uri.base] stays constant,
/// clearing when reaching [maxEntries] or when [Uri.base] changes.
class FileUriCache {
  /// Creates a cache that holds up to [maxEntries] resolved paths.
  FileUriCache({this.maxEntries = defaultMaxEntries});

  /// Maximum distinct paths kept before the cache clears.
  static const int defaultMaxEntries = 65536;

  /// Maximum distinct paths kept before the cache clears.
  final int maxEntries;

  final Map<String, Uri> _entries = {};
  Uri? _base;

  /// How many paths are currently kept.
  int get length => _entries.length;

  /// The base URI the kept entries were resolved against, or null before the
  /// first lookup or after [clear].
  Uri? get base => _base;

  /// Clears all cached entries and forgets [base].
  void clear() {
    _entries.clear();
    _base = null;
  }

  /// Resolves [path] against [baseOverride] (defaulting to [Uri.base]),
  /// reusing the same [Uri] instance across calls while [base] matches.
  Uri resolve(String path, {Uri? baseOverride}) {
    final Uri currentBase = baseOverride ?? Uri.base;
    if (_base != currentBase) {
      _entries.clear();
      _base = currentBase;
    }
    final Uri? cached = _entries[path];
    if (cached != null) return cached;
    final Uri resolved = currentBase.resolveUri(Uri.file(path));
    if (maxEntries > 0) {
      if (_entries.length >= maxEntries) _entries.clear();
      _entries[path] = resolved;
    }
    return resolved;
  }
}
