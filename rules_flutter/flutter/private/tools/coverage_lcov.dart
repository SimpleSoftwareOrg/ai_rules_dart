// LCOV formatting and coverage path mapping for the Flutter test coverage
// collector.

/// One source file's coverage collected from the VM.
class LcovFile {
  /// Creates a coverage record, empty when [lineHits] is omitted.
  LcovFile({
    Map<int, int>? lineHits,
    this.funcNames,
    this.funcHits,
    this.branchHits,
  }) : lineHits = lineHits ?? <int, int>{};

  /// Map from line number to hit count.
  final Map<int, int> lineHits;

  /// Map from a function's first line to its name, or null when function
  /// coverage was not collected.
  Map<int, String>? funcNames;

  /// Map from a function's first line to its hit count, or null when function
  /// coverage was not collected.
  Map<int, int>? funcHits;

  /// Map from a branch line to its hit count, or null when branch coverage was
  /// not collected.
  Map<int, int>? branchHits;
}

/// LCOV text for [files], one record per file in path order.
///
/// Unlike `package:coverage`'s formatter this writes `FNDA:0,<name>` for a
/// function that never ran, so `FNF` and `FNH` agree with the records.
String formatLcov(
  Map<String, LcovFile> files, {
  bool includeBranchSummary = false,
}) {
  final buffer = StringBuffer();
  for (final String path in files.keys.toList()..sort()) {
    buffer.writeln('SF:$path');
    _writeFunctions(buffer, files[path]!);
    _writeLines(buffer, files[path]!, includeBranchSummary);
    buffer.writeln('end_of_record');
  }
  return buffer.toString();
}

void _writeFunctions(StringBuffer buffer, LcovFile file) {
  final Map<int, String>? names = file.funcNames;
  final Map<int, int>? counts = file.funcHits;
  if (names == null || counts == null) return;
  final List<int> lines = names.keys.toList()..sort();
  var hitFunctions = 0;
  for (final line in lines) {
    buffer.writeln('FN:$line,${names[line]}');
  }
  for (final line in lines) {
    final int count = counts[line] ?? 0;
    if (count > 0) hitFunctions++;
    buffer.writeln('FNDA:$count,${names[line]}');
  }
  buffer
    ..writeln('FNF:${lines.length}')
    ..writeln('FNH:$hitFunctions');
}

void _writeLines(
  StringBuffer buffer,
  LcovFile file,
  bool includeBranchSummary,
) {
  final Map<int, int> lineHits = file.lineHits;
  for (final int line in lineHits.keys.toList()..sort()) {
    buffer.writeln('DA:$line,${lineHits[line]}');
  }
  final int hit = lineHits.values.where((count) => count > 0).length;
  buffer
    ..writeln('LF:${lineHits.length}')
    ..writeln('LH:$hit');
  final Map<int, int>? branches = file.branchHits;
  if (branches == null) return;
  for (final int line in branches.keys.toList()..sort()) {
    buffer.writeln('BRDA:$line,0,0,${branches[line]}');
  }
  if (!includeBranchSummary) return;
  final int hitBranches = branches.values.where((count) => count > 0).length;
  buffer
    ..writeln('BRF:${branches.length}')
    ..writeln('BRH:$hitBranches');
}

/// The exec paths of a coverage map, and how a reported URI finds one.
class ExecPaths {
  /// Builds an exec-path resolver from [uriMap].
  ExecPaths(Map<String, String> uriMap)
    : _byUri = {
        for (final MapEntry<String, String> e in uriMap.entries)
          e.key: execPath(e.value),
      } {
    final suffixes = <String, String>{
      for (final MapEntry<String, String> e in _byUri.entries) e.value: e.value,
      // A key that is no URI is a path the VM may report under another root: a
      // staged file that is listed by the path it was staged from.
      for (final MapEntry<String, String> e in _byUri.entries)
        if (!e.key.contains(':')) execPath(e.key): e.value,
    };
    _suffixes = suffixes.keys.toList()
      ..sort(
        (a, b) => a.length != b.length ? b.length - a.length : a.compareTo(b),
      );
    _targets = suffixes;
  }

  final Map<String, String> _byUri;
  late final List<String> _suffixes;
  late final Map<String, String> _targets;

  /// The exec paths the map names.
  Set<String> get mapped => _byUri.values.toSet();

  /// The exec path of [scriptUri]: the map's own entry, else, for a `file:`
  /// URI, the entry whose exec path is the longest tail of its path.
  String? resolve(String scriptUri) {
    final String? direct = _byUri[scriptUri];
    if (direct != null) return direct;
    final Uri? uri = Uri.tryParse(scriptUri);
    if (uri == null || uri.scheme != 'file') return null;
    final filePath = '/${uri.pathSegments.join('/')}';
    for (final String suffix in _suffixes) {
      if (filePath == '/$suffix' || filePath.endsWith('/$suffix')) {
        return _targets[suffix];
      }
    }
    return null;
  }
}

/// A path as an exec path: forward slashes, no leading `./`, and an external
/// repository's `../repo` as the `external/repo` it sits at under the exec root.
/// `external/repo/...` and `bazel-out/<cfg>/...` are kept as they are.
String execPath(String path) {
  String out = path.trim().replaceAll(r'\', '/');
  while (out.startsWith('./')) {
    out = out.substring(2);
  }
  return out.startsWith('../') ? 'external/${out.substring(3)}' : out;
}

/// The paths a `COVERAGE_MANIFEST` lists, as exec paths.
Set<String> parseManifest(Iterable<String> lines) => {
  for (final line in lines)
    if (line.trim().isNotEmpty) execPath(line),
};
