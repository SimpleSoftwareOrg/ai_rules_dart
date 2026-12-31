// Writes a `dart_test`'s `<name>.coverage_map.json`: the map from the source
// URIs the VM reports to the exec paths of the files. `dart_test` runs this under
// `bazel coverage` only, so the sources reach it as records of a params file
// that Bazel expands lazily from the depset of the test's closure.
//
// The params file (one value per line) is what `write_coverage_map` in
// `dart/private/coverage_map.bzl` writes, after the `--coverage-map` tag:
//
//   <out>                                  where to write the finished map
//   --unused-inputs-out <file>             optional; where to write the exec
//                                          paths of non-directory source inputs
//                                          for `unused_inputs_list`
//   --scheme <scheme>                      optional; multi-root URI scheme
//                                          (default `org-dartlang-root`)
//   --package <name> <prefix> <lib_root>   a package the compile resolves against;
//                                          <prefix> is its `lib/` short path
//   --origin-map <file>                    a `dart_source_set` origin map, once per set
//   --dir <path> <short_path>              a directory source (tree artifact)
//   --file <path> <short_path>             one Dart file, outside or inside some `--dir`
//   --ignores-out <file>                   optional; where to write the
//                                          `// coverage:ignore-*` lines
//   --kernel <file>                        a kernel the test runs from
//   --part-ref <ref> <dill>                a shared part manifest and dill;
//                                          <dill> counts when <ref> is non-empty
//   --instrumented <path>                  a source the instrumentation filter selects
//   --every-source                         read the instrumented sources that no kernel holds too
//
// Every value of the finished map is an exec path, as `COVERAGE_MANIFEST`
// lists it. A file a `dart_source_set` staged maps to the exec path
// of the input it was staged from; any other file maps to its own.
//
// The ignores file is a JSON object of the exec path of a source to its lines
// that hold a `coverage:ignore-` comment, by number from 1. The launcher parses
// them as it would the source, so an unbalanced block fails the test that covers
// the file, not this action. Only the instrumented sources that a kernel holds
// are opened; the others are unused inputs, as no line of them can be reported.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'dill_reader.dart';

/// The first line of a params file that asks for a coverage map.
const String requestTag = '--coverage-map';

/// The default multi-root URI scheme used when `--scheme` is omitted.
const String defaultScheme = 'org-dartlang-root';

/// A failure to read the request or to map a file. The message is for the log.
class CoverageMapError implements Exception {
  CoverageMapError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A directory source and the package whose root it is.
class SourceDir {
  const SourceDir({
    required this.path,
    required this.shortPath,
    required this.packageName,
  });

  final String path;
  final String shortPath;
  final String packageName;
}

/// One Dart file found inside a [SourceDir], or outside every one.
class MemberFile {
  const MemberFile({required this.path, required this.shortPath});

  final String path;
  final String shortPath;
}

/// A package the compile resolves against.
class PackageRoot {
  const PackageRoot({
    required this.name,
    required this.libPrefix,
    required this.libRoot,
  });

  final String name;
  final String libPrefix;
  final String libRoot;
}

/// A parsed request.
class CoverageMapRequest {
  CoverageMapRequest({
    required this.out,
    required this.packages,
    required this.originMaps,
    required this.dirs,
    required this.files,
    this.unusedInputsOut,
    this.scheme = defaultScheme,
    this.ignoresOut,
    this.kernels = const [],
    this.partRefs = const [],
    this.instrumented = const [],
    this.everySource = false,
  });

  final String out;
  final List<PackageRoot> packages;
  final List<String> originMaps;
  final List<SourceDir> dirs;
  final List<MemberFile> files;

  /// Where to write non-directory source exec paths for `unused_inputs_list`.
  final String? unusedInputsOut;

  /// The multi-root URI scheme (without trailing colon or slashes).
  final String scheme;

  /// Where to write the `// coverage:ignore-*` lines, if anywhere.
  final String? ignoresOut;

  /// The kernels the test runs from.
  final List<String> kernels;

  /// Shared part `(ref, dill)` pairs; `dill` is read only when `ref` is non-empty.
  final List<({String ref, String dill})> partRefs;

  /// The exec paths of the sources the instrumentation filter selects.
  final List<String> instrumented;

  /// Whether sources that no kernel of [kernels] holds are read too.
  final bool everySource;
}

String _normalizeScheme(String raw) {
  final String scheme = raw.endsWith(':')
      ? raw.substring(0, raw.length - 1)
      : raw;
  if (scheme.isEmpty || scheme.contains('/') || scheme.contains(':')) {
    throw CoverageMapError('invalid URI scheme "$raw"');
  }
  return scheme;
}

/// Parses the params file's lines after the tag.
CoverageMapRequest parseCoverageMapRequest(List<String> lines) {
  var i = 0;
  String next() {
    if (i >= lines.length) {
      throw CoverageMapError('params file ends inside a record');
    }
    return lines[i++];
  }

  final String out = next();
  String? unusedInputsOut;
  String scheme = defaultScheme;
  final packages = <PackageRoot>[];
  final originMaps = <String>[];
  final dirs = <SourceDir>[];
  final files = <MemberFile>[];
  String? ignoresOut;
  final kernels = <String>[];
  final partRefs = <({String ref, String dill})>[];
  final instrumented = <String>[];
  var everySource = false;
  while (i < lines.length) {
    final String tag = next();
    switch (tag) {
      case '--unused-inputs-out':
        unusedInputsOut = next();
      case '--scheme':
        scheme = _normalizeScheme(next());
      case '--package':
        packages.add(
          PackageRoot(name: next(), libPrefix: next(), libRoot: next()),
        );
      case '--origin-map':
        originMaps.add(next());
      case '--dir':
        final String path = _slash(next());
        final String shortPath = _slash(next());
        dirs.add(
          SourceDir(
            path: path,
            shortPath: shortPath,
            packageName: _rootedAt(packages, shortPath, path),
          ),
        );
      case '--file':
        files.add(MemberFile(path: _slash(next()), shortPath: _slash(next())));
      case '--ignores-out':
        ignoresOut = next();
      case '--kernel':
        kernels.add(next());
      case '--part-ref':
        partRefs.add((ref: next(), dill: next()));
      case '--instrumented':
        instrumented.add(_slash(next()));
      case '--every-source':
        everySource = true;
      default:
        throw CoverageMapError('unknown record "$tag" in params file');
    }
  }
  return CoverageMapRequest(
    out: out,
    packages: packages,
    originMaps: originMaps,
    dirs: dirs,
    files: files,
    unusedInputsOut: unusedInputsOut,
    scheme: scheme,
    ignoresOut: ignoresOut,
    kernels: kernels,
    partRefs: partRefs,
    instrumented: instrumented,
    everySource: everySource,
  );
}

/// The name of the first package whose `lib_root` is [shortPath].
String _rootedAt(List<PackageRoot> packages, String shortPath, String path) {
  for (final pkg in packages) {
    if (pkg.libRoot == shortPath) return pkg.name;
  }
  throw CoverageMapError(
    'the directory source `$shortPath` ($path) is the root of no Dart '
    'package, so its files cannot be mapped for `bazel coverage`. Pass it as a '
    '`dart_library(srcs_dir = ...)`.',
  );
}

/// The entries for Dart files outside every directory source.
///
/// Each file gets its multi-root [scheme] URI (default `org-dartlang-root`)
/// and, when it is under the `lib/` of a package, its `package:` URI. The
/// deepest matching `lib/` wins, and the first package listed wins a tie. Both
/// name the file's exec path.
Map<String, String> plainEntries({
  required List<PackageRoot> packages,
  required List<MemberFile> files,
  String scheme = defaultScheme,
}) {
  final String normScheme = _normalizeScheme(scheme);
  final byPrefix = <String, PackageRoot>{};
  for (final pkg in packages) {
    byPrefix.putIfAbsent(pkg.libPrefix, () => pkg);
  }
  final entries = <String, String>{};
  for (final file in files) {
    final String execPath = _slash(file.path);
    final String shortPath = _slash(file.shortPath);
    entries['$normScheme:///${_stable(shortPath)}'] = execPath;
    final PackageRoot? owner = _deepestOwner(byPrefix, shortPath);
    if (owner != null) {
      final String rel = shortPath.substring(owner.libPrefix.length);
      entries['package:${owner.name}/$rel'] = execPath;
    }
  }
  return entries;
}

PackageRoot? _deepestOwner(Map<String, PackageRoot> byPrefix, String path) {
  int end = path.lastIndexOf('/');
  while (end >= 0) {
    final PackageRoot? owner = byPrefix[path.substring(0, end + 1)];
    if (owner != null) return owner;
    end = end == 0 ? -1 : path.lastIndexOf('/', end - 1);
  }
  return null;
}

/// The entries [files] add to a coverage map.
///
/// [origins] maps a staged file's path to the exec path of its input. Each file
/// gets its multi-root [scheme] URI (default `org-dartlang-root`), its `package:`
/// URI when it is under the `lib/` of the package its directory roots, and, when
/// it was staged, its own path, so the `file:` URI the VM reports for the staged
/// file resolves too.
Map<String, String> expandDirectories({
  required List<SourceDir> dirs,
  required List<MemberFile> files,
  required Map<String, String> origins,
  String scheme = defaultScheme,
}) {
  final String normScheme = _normalizeScheme(scheme);
  final normOrigins = <String, String>{
    for (final e in origins.entries) _slash(e.key): _slash(e.value),
  };
  final entries = <String, String>{};
  for (final file in files) {
    final String path = _slash(file.path);
    final String shortPath = _slash(file.shortPath);
    final SourceDir dir = _owner(dirs, path);
    final String dirPath = _slash(dir.path);
    final String origin = normOrigins[path] ?? path;
    entries['$normScheme:///${_stable(shortPath)}'] = origin;
    final String rel = path.substring(dirPath.length + 1);
    if (rel.startsWith('lib/')) {
      entries['package:${dir.packageName}/${rel.substring(4)}'] = origin;
    }
    if (origin != path) entries[path] = origin;
  }
  return entries;
}

/// [path] with `/` separators.
String _slash(String path) => path.replaceAll(r'\', '/');

/// A short path with `../repo` turned into `external/repo`.
String _stable(String shortPath) => shortPath.startsWith('../')
    ? 'external/${shortPath.substring(3)}'
    : shortPath;

SourceDir _owner(List<SourceDir> dirs, String filePath) {
  SourceDir? best;
  for (final dir in dirs) {
    final String dirPath = _slash(dir.path);
    if (!filePath.startsWith('$dirPath/')) continue;
    if (best == null || dirPath.length > _slash(best.path).length) best = dir;
  }
  if (best == null) {
    throw CoverageMapError('$filePath is in none of the listed directories');
  }
  return best;
}

Map<String, String> _readStringMap(String path) {
  final Object? decoded;
  try {
    decoded = jsonDecode(File(path).readAsStringSync());
  } on FileSystemException catch (e) {
    throw CoverageMapError('cannot read $path: ${e.message}');
  } on FormatException catch (e) {
    throw CoverageMapError('$path is not JSON: ${e.message}');
  }
  if (decoded is! Map<String, dynamic>) {
    throw CoverageMapError('$path is not a JSON object');
  }
  return {for (final e in decoded.entries) e.key: '${e.value}'};
}

/// Runs a request: reads the maps it names and writes the finished one.
///
/// When `--unused-inputs-out` is set, also writes one exec path per line for
/// every `--file` outside every `--dir` and every `--instrumented` file that was
/// not opened. Directory sources (`--dir`), files inside them, `--origin-map`
/// files, kernels, params files, and tools are omitted so Bazel continues to
/// track them as used inputs.
void writeCoverageMap(List<String> lines) {
  final CoverageMapRequest request = parseCoverageMapRequest(lines);
  final List<MemberFile> plain;
  final Map<String, String> entries;
  if (request.dirs.isEmpty) {
    plain = request.files;
    entries = _sortedByKey(
      plainEntries(
        packages: request.packages,
        files: plain,
        scheme: request.scheme,
      ),
    );
  } else {
    final origins = <String, String>{};
    for (final String path in request.originMaps) {
      origins.addAll(_readStringMap(path));
    }
    final List<MemberFile> inDir = [];
    plain = [];
    for (final MemberFile file in request.files) {
      (_isInside(request.dirs, file) ? inDir : plain).add(file);
    }
    entries = <String, String>{
      ..._sortedByKey(
        plainEntries(
          packages: request.packages,
          files: plain,
          scheme: request.scheme,
        ),
      ),
      ...expandDirectories(
        dirs: request.dirs,
        files: inDir,
        origins: origins,
        scheme: request.scheme,
      ),
    };
  }
  File(request.out).writeAsStringSync(jsonEncode(entries));
  final Set<String> opened = _writeIgnores(request, entries);
  if (request.unusedInputsOut case final String unusedOut) {
    final Set<String> unused = <String>{
      for (final MemberFile file in plain) file.path,
      ...request.instrumented,
    }.difference(opened);
    File(unusedOut).writeAsStringSync(unused.map((String p) => '$p\n').join());
  }
}

/// Writes the ignores file, when asked, and returns the sources it opened.
Set<String> _writeIgnores(
  CoverageMapRequest request,
  Map<String, String> entries,
) {
  final String? out = request.ignoresOut;
  if (out == null) return const {};
  final activeKernels = <String>[
    ...request.kernels,
    for (final ({String ref, String dill}) part in request.partRefs)
      if (_partRefUsed(part.ref)) part.dill,
  ];
  final Set<String>? held = request.everySource
      ? null
      : heldSources(activeKernels, entries, scheme: request.scheme);
  final Set<String> opened = request.instrumented.toSet();
  if (held != null) opened.retainAll(held);
  // A source that is not read is there with null, so that the launcher can tell
  // it from one without a comment.
  final ignores = <String, Map<String, String>?>{};
  for (final String path in request.instrumented.toSet().toList()..sort()) {
    final Map<String, String>? lines = opened.contains(path)
        ? ignoreLines(path)
        : null;
    if (lines == null || lines.isNotEmpty) ignores[path] = lines;
  }
  File(out).writeAsStringSync(jsonEncode(ignores));
  return opened;
}

bool _partRefUsed(String path) {
  try {
    return File(path).readAsStringSync().trim().isNotEmpty;
  } on FileSystemException catch (e) {
    throw CoverageMapError('cannot read $path: ${e.message}');
  }
}

/// The exec paths of the sources that [kernels] hold, part files included, or
/// null when one of them cannot be read or names a source by a host path, which
/// the launcher matches loosely: every source counts then.
///
/// [entries] is the finished map. The launcher reports a script only when the
/// map names its URI, so a kernel's source without an entry is never reported.
Set<String>? heldSources(
  List<String> kernels,
  Map<String, String> entries, {
  required String scheme,
}) {
  final held = <String>{};
  for (final kernel in kernels) {
    final Uint8List bytes = File(kernel).readAsBytesSync();
    // The shared part of a test that uses none.
    if (bytes.isEmpty) continue;
    final List<String>? uris = dillSourceUris(bytes);
    if (uris == null) return null;
    for (final String uri in uris) {
      if (uri.startsWith('file:')) return null;
      // The kernel percent-encodes a path, the map does not.
      final String? rooted = keyOfDillSourceUri(uri, '$scheme:///', (_) => '');
      final String? path = entries[uri] ?? entries['$scheme:///$rooted'];
      if (path != null) held.add(path);
    }
  }
  return held;
}

/// The lines of the source at [path] that hold a `coverage:ignore-` comment, by
/// number from 1. A file that cannot be read has none, as for the launcher.
Map<String, String> ignoreLines(String path) {
  final List<String> lines;
  try {
    lines = File(path).readAsLinesSync();
  } on FileSystemException {
    return const {};
  }
  return {
    for (final (i, line) in lines.indexed)
      if (line.contains('coverage:ignore-')) '${i + 1}': line,
  };
}

/// [map] in key order, which is how the analysis-time `json.encode` wrote the
/// entries of the sources outside directories; entries of directories follow.
Map<String, String> _sortedByKey(Map<String, String> map) => Map.fromEntries(
  map.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
);

bool _isInside(List<SourceDir> dirs, MemberFile file) =>
    dirs.any((dir) => file.path.startsWith('${dir.path}/'));
