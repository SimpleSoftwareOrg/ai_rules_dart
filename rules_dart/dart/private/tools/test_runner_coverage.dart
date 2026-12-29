// @dart=3.11
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:coverage/coverage.dart';
// `coverage.dart` does not export the one parser of `// coverage:ignore-*`.
import 'package:coverage/src/util.dart' show getIgnoredLines;

/// LCOV collection for `bazel coverage`, used by the `dart_test` launcher.
///
/// Bazel asks a test for coverage by setting `COVERAGE_OUTPUT_FILE` (where the
/// LCOV goes) and, optionally, `COVERAGE_MANIFEST` (the files it instruments).
/// The launcher then starts the VM with [CoverageConfig.vmFlags] and attaches
/// `CoverageSession` (in `test_runner_coverage_vm.dart`): it reads the VM
/// service URI the VM publishes, collects every isolate as it pauses at exit,
/// lets each one exit, and writes LCOV with function and branch records. The VM
/// keeps the test's own stdio, so what the test prints still reaches test.log
/// even if it hangs until Bazel kills it.
///
/// The pure half, [lcovFromCoverage] and [lcovFromHitMaps], takes data and no
/// process: the collected JSON or hit maps, the map from the source URIs the VM
/// reports to workspace-relative paths (written by `dart_test` as
/// `RULES_DART_COVERAGE_MAP`), and the manifest. `// coverage:ignore-line`,
/// `// coverage:ignore-start`/`// coverage:ignore-end`, and
/// `// coverage:ignore-file` comments are honoured by default, as in
/// `package:coverage`. `dart_test` writes them to `RULES_DART_COVERAGE_IGNORES`;
/// a file that is not in there is read, where it can be.

/// One line printed to stderr when a coverage file is empty because the loaded
/// libraries that coverage counts have no line that can run, only constants for
/// example.
const nothingToCountMessage =
    'dart_test: the loaded libraries that coverage counts have no functions, '
    'so the coverage file is empty.';

/// How long the VM may take to publish its service URI.
const _serviceUriTimeout = Duration(seconds: 60);

/// The failure of a coverage run, with the message that names what failed.
class CoverageFailure implements Exception {
  CoverageFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What Bazel asked for and where the pieces are, for one test run.
class CoverageConfig {
  CoverageConfig({
    required this.output,
    required this.uriMapPath,
    required this.manifestPath,
    required this.generatedPath,
    required this.serviceInfoPath,
    this.resolveSource,
    this.ignores,
  });

  /// The configuration for a run, or `null` when Bazel did not ask for
  /// coverage: `COVERAGE_OUTPUT_FILE` unset or empty.
  ///
  /// [locate] resolves a runfiles path to a file on disk. The map is
  /// mandatory under coverage: without it no `SF:` could be made workspace
  /// relative, so its absence is a [CoverageFailure], not an empty report.
  /// When [tryLocate] is given, a source file that `RULES_DART_COVERAGE_IGNORES`
  /// does not list is looked for in the runfiles, where a test's `data` can be.
  static CoverageConfig? fromEnvironment(
    Map<String, String> env, {
    required String Function(String) locate,
    String? Function(String)? tryLocate,
  }) {
    final String? output = env['COVERAGE_OUTPUT_FILE'];
    if (output == null || output.isEmpty) return null;
    final String? mapKey = env['RULES_DART_COVERAGE_MAP'];
    if (mapKey == null || mapKey.isEmpty) {
      throw CoverageFailure(
        'COVERAGE_OUTPUT_FILE is set but RULES_DART_COVERAGE_MAP is not: '
        'this test was not built by a dart_test that writes a coverage map',
      );
    }
    final String? manifest = env['COVERAGE_MANIFEST'];
    final String? generatedKey = env['RULES_DART_COVERAGE_GENERATED'];
    final String? workspace = _workspaceName(env, mapKey);
    final String uriMapPath = locate(mapKey);
    final String? ignoresKey = env['RULES_DART_COVERAGE_IGNORES'];
    return CoverageConfig(
      output: output,
      uriMapPath: uriMapPath,
      manifestPath: manifest == null || manifest.isEmpty ? null : manifest,
      generatedPath: generatedKey == null || generatedKey.isEmpty
          ? null
          : locate(generatedKey),
      // Per process, so a stale file from an earlier run is never read.
      serviceInfoPath:
          '${env['TEST_TMPDIR'] ?? Directory.systemTemp.path}/'
          'rules_dart_vm_service_$pid.json',
      resolveSource: tryLocate == null
          ? null
          : (String exec) => _locateExecSource(exec, workspace, tryLocate),
      ignores: ignoresKey == null || ignoresKey.isEmpty
          ? null
          : IgnoreComments.read(
              locate(ignoresKey),
              (String exec) => runfilePath(exec, workspace, mapKey, uriMapPath),
            ),
    );
  }

  final String output;
  final String uriMapPath;
  final String? manifestPath;

  /// The generated Dart files the instrumentation filter selected, one exec
  /// path per line. `COVERAGE_MANIFEST` lists source files only, so these join it.
  final String? generatedPath;
  final String serviceInfoPath;

  /// Resolves a workspace-relative or `bazel-out/...` exec path to a readable
  /// source file path on disk (for `// coverage:ignore-*` comments), or `null`.
  final String? Function(String execPath)? resolveSource;

  /// The `// coverage:ignore-*` lines `dart_test` found in the sources, if any.
  final IgnoreComments? ignores;

  /// The VM flags that make the VM collectable: it serves on a free port
  /// directly from the VM without DDS or the external VM service isolate
  /// snapshot (neither snapshot is in `runtime_files`), writes the URI it
  /// chose to [serviceInfoPath], holds every isolate at exit until it has been
  /// collected, and records branch coverage. The launcher is the sole VM
  /// service client, so starting DDS is unnecessary.
  /// `--ignore-unrecognized-flags` keeps SDKs before 3.14 (which lack
  /// `--disable-experimental-vm-service`) working even when `test_runner` is
  /// prebuilt on a newer SDK.
  List<String> get vmFlags => [
    '--ignore-unrecognized-flags',
    '--pause-isolates-on-exit',
    '--enable-vm-service=0',
    '--branch-coverage',
    '--disable-experimental-vm-service',
    '--no-dds',
    '--write-service-info=$serviceInfoPath',
  ];
}

/// The `// coverage:ignore-*` lines of the sources a test runs, which
/// `dart_test` wrote so that the test needs none of the sources.
class IgnoreComments {
  IgnoreComments(this._lines, this._shownPath);

  /// Reads the JSON object at [path]: exec path to line number to line, or to
  /// null for a source the build did not read. [shownPath] is how a message names the file of an exec path.
  factory IgnoreComments.read(
    String path,
    String Function(String execPath) shownPath,
  ) => IgnoreComments({
    for (final MapEntry<String, dynamic> e in _readJsonObject(
      path,
      'coverage ignores',
    ).entries)
      e.key: switch (e.value) {
        final Map<String, dynamic> lines => {
          for (final MapEntry<String, dynamic> line in lines.entries)
            int.parse(line.key): line.value as String,
        },
        _ => null,
      },
  }, shownPath);

  final Map<String, Map<int, String>?> _lines;
  final String Function(String execPath) _shownPath;

  bool contains(String execPath) => _lines[execPath] != null;

  /// Whether the build did not read the file at [execPath], because no kernel it
  /// knows of holds it: nothing is known of its comments then.
  bool isUnread(String execPath) =>
      _lines.containsKey(execPath) && !contains(execPath);

  /// The ranges `package:coverage` finds in the file at [execPath], or null when
  /// the whole file is ignored. An unbalanced block is a [FormatException].
  List<List<int>>? rangesOf(String execPath) {
    final Map<int, String> found = _lines[execPath]!;
    final int last = found.keys.reduce((a, b) => a > b ? a : b);
    return getIgnoredLines(_shownPath(execPath), [
      for (var line = 1; line <= last; line++) found[line] ?? '',
    ]);
  }
}

/// Why the report of a test that ran the source at [execPath] cannot be right.
String unreadSource(String execPath) =>
    'the test ran $execPath from a program that the build does not know, so '
    'its coverage:ignore comments are missing; add the file to the data of '
    'the test';

/// The outcome of [lcovFromCoverage]: the LCOV text, a process exit code and
/// the message to print when that code is not zero.
typedef LcovResult = ({String lcov, int exitCode, String? error});

/// Maps collected coverage to LCOV text with exec-path `SF:` records.
///
/// [coverageJson] is `package:coverage`'s `{"coverage": [...]}` collection.
/// See [lcovFromHitMaps] for how URIs, [manifest], [partial], [scoped],
/// [checkIgnoredLines], [resolveSource], and [ignoredLinesInFilesCache] control
/// the report.
LcovResult lcovFromCoverage({
  required Map<String, dynamic> coverageJson,
  required Map<String, String> uriMap,
  Set<String>? manifest,
  List<String> partial = const [],
  bool scoped = false,
  bool checkIgnoredLines = true,
  String? Function(String execPath)? resolveSource,
  IgnoreComments? ignores,
  Map<String, List<List<int>>?>? ignoredLinesInFilesCache,
}) {
  if (partial.isNotEmpty) {
    return (
      lcov: '',
      exitCode: 1,
      error: 'partial coverage collection: ${partial.join('; ')}',
    );
  }
  final List<Map<String, dynamic>>? raw = (coverageJson['coverage'] as List?)
      ?.whereType<Map<String, dynamic>>()
      .toList();
  if (raw == null || (raw.isEmpty && !scoped)) {
    return (
      lcov: '',
      exitCode: 1,
      error: 'the VM reported no coverage for any isolate',
    );
  }
  final Map<String, HitMap> hits = HitMap.parseJsonSync(
    raw,
    checkIgnoredLines: false,
    ignoredLinesInFilesCache: {},
    resolver: _IdentityResolver(),
  );
  return lcovFromHitMaps(
    hits: hits,
    uriMap: uriMap,
    manifest: manifest,
    partial: partial,
    scoped: scoped,
    isolatesCollected: raw.isEmpty ? 0 : 1,
    checkIgnoredLines: checkIgnoredLines,
    resolveSource: resolveSource,
    ignores: ignores,
    ignoredLinesInFilesCache: ignoredLinesInFilesCache,
  );
}

/// Maps collected [hits] (keyed by script URI) to LCOV text with exec-path
/// `SF:` records.
///
/// [uriMap] maps each source URI the VM reports to the exec path of its file
/// (`pkg/lib/a.dart`, `external/repo/lib/x.dart`,
/// `bazel-out/<cfg>/bin/pkg/lib/a.g.dart`); a source it does not name (the SDK,
/// `package:test`) is not part of the report. A `file:` URI the VM reports that
/// the map does not name is resolved by the longest exec path it ends with, so
/// the execroot it sits in need not be known. A non-null [manifest] keeps only
/// the files it lists. When [checkIgnoredLines] is true (the default), lines and
/// files excluded by `// coverage:ignore-line`, `// coverage:ignore-start`/`end`,
/// and `// coverage:ignore-file` are omitted when [ignores] lists the file, or
/// when it is readable via [resolveSource], the exec path on disk, or a `file:`
/// URI in [hits]; an unreadable file falls back to keeping all hits. An
/// unbalanced ignore directive fails the report, and so does a file that
/// [ignores] lists as not read and [resolveSource] does not find. Every entry of [partial] names an isolate that did
/// not report before the collection: any entry makes the result a failure with
/// no LCOV, since a truncated report must never pass for a complete one. A
/// collection with no isolate coverage at all is a failure too, unless it was
/// [scoped] to the packages [packagesToCollect] names. Last, a report that holds
/// none of the files it was meant to (every `.dart` file of the manifest, or
/// without a manifest every mapped file) is a failure naming them: an empty
/// report is only right when nothing was to be instrumented, when every matched
/// file was excluded by `// coverage:ignore-file`, or when the VM said that the
/// loaded files have [nothingToCount].
LcovResult lcovFromHitMaps({
  required Map<String, HitMap> hits,
  required Map<String, String> uriMap,
  Set<String>? manifest,
  List<String> partial = const [],
  bool scoped = false,
  bool nothingToCount = false,
  int? isolatesCollected,
  bool checkIgnoredLines = true,
  String? Function(String execPath)? resolveSource,
  IgnoreComments? ignores,
  Map<String, List<List<int>>?>? ignoredLinesInFilesCache,
}) {
  if (partial.isNotEmpty) {
    return (
      lcov: '',
      exitCode: 1,
      error: 'partial coverage collection: ${partial.join('; ')}',
    );
  }
  if ((isolatesCollected != null ? isolatesCollected == 0 : hits.isEmpty) &&
      !scoped) {
    return (
      lcov: '',
      exitCode: 1,
      error: 'the VM reported no coverage for any isolate',
    );
  }
  final paths = ExecPaths(uriMap);
  final byPath = <String, HitMap>{};
  final urisByPath = <String, List<String>>{};
  for (final MapEntry<String, HitMap> entry in hits.entries) {
    final String? path = paths.resolve(entry.key);
    if (path == null) continue;
    if (manifest != null && !manifest.contains(path)) continue;
    byPath.merge({path: entry.value});
    urisByPath.putIfAbsent(path, () => <String>[]).add(entry.key);
  }
  if (byPath.isEmpty) {
    return nothingToCount
        ? (lcov: '', exitCode: 0, error: null)
        : _emptyReport(paths.mapped, manifest);
  }
  if (!checkIgnoredLines) {
    return (lcov: _formatLcov(byPath), exitCode: 0, error: null);
  }
  final Map<String, List<List<int>>?> cache =
      ignoredLinesInFilesCache ?? <String, List<List<int>>?>{};
  final Map<String, HitMap> filtered;
  try {
    if (ignores != null) {
      for (final String path in byPath.keys) {
        if (ignores.contains(path)) {
          cache.putIfAbsent(path, () => ignores.rangesOf(path));
        } else if (ignores.isUnread(path) &&
            resolveSource?.call(path) == null) {
          throw FormatException(unreadSource(path));
        }
      }
    }
    filtered = _filterIgnoredHitMaps(
      byPath,
      cache: cache,
      resolver: _SourceResolver(
        urisByPath: urisByPath,
        resolveSource: resolveSource,
      ),
    );
  } on FormatException catch (e) {
    return (lcov: '', exitCode: 1, error: e.message);
  }
  return (lcov: _formatLcov(filtered), exitCode: 0, error: null);
}

Map<String, HitMap> _filterIgnoredHitMaps(
  Map<String, HitMap> byPath, {
  required Map<String, List<List<int>>?> cache,
  required Resolver resolver,
}) {
  final Map<String, HitMap> filtered = byPath.filterIgnored(
    ignoredLinesInFilesCache: cache,
    resolver: resolver,
  );
  return <String, HitMap>{
    for (final MapEntry<String, HitMap> entry in filtered.entries)
      entry.key: _withoutIgnoredFuncNames(entry.value, cache[entry.key]),
  };
}

HitMap _withoutIgnoredFuncNames(HitMap map, List<List<int>>? ignored) {
  final Map<int, String>? funcNames = map.funcNames;
  if (ignored == null || ignored.isEmpty || funcNames == null) return map;
  return HitMap(map.lineHits, map.funcHits, <int, String>{
    for (final MapEntry<int, String> entry in funcNames.entries)
      if (!_isLineIgnored(ignored, entry.key)) entry.key: entry.value,
  }, map.branchHits);
}

bool _isLineIgnored(List<List<int>> ranges, int line) {
  for (final range in ranges) {
    if (line >= range[0] && line <= range[1]) return true;
  }
  return false;
}

/// LCOV text for [hits], one record per file in path order.
///
/// Unlike `package:coverage`'s formatter this writes `FNDA:0,<name>` for a
/// function that never ran, so `FNF` and `FNH` agree with the records.
String _formatLcov(Map<String, HitMap> hits) {
  final buffer = StringBuffer();
  for (final String path in hits.keys.toList()..sort()) {
    buffer.writeln('SF:$path');
    _writeFunctions(buffer, hits[path]!);
    _writeLines(buffer, hits[path]!);
    buffer.writeln('end_of_record');
  }
  return buffer.toString();
}

void _writeFunctions(StringBuffer buffer, HitMap map) {
  final Map<int, String>? names = map.funcNames;
  final Map<int, int>? counts = map.funcHits;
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

void _writeLines(StringBuffer buffer, HitMap map) {
  final Map<int, int> lineHits = map.lineHits;
  for (final int line in lineHits.keys.toList()..sort()) {
    buffer.writeln('DA:$line,${lineHits[line]}');
  }
  final int hit = lineHits.values.where((count) => count > 0).length;
  buffer
    ..writeln('LF:${lineHits.length}')
    ..writeln('LH:$hit');
  final Map<int, int>? branches = map.branchHits;
  if (branches == null) return;
  for (final int line in branches.keys.toList()..sort()) {
    buffer.writeln('BRDA:$line,0,0,${branches[line]}');
  }
}

/// The result when no reported file was in the report: a failure naming the
/// `.dart` files the [manifest] lists (the mapped files without a manifest),
/// unless there were none.
LcovResult _emptyReport(Set<String> mapped, Set<String>? manifest) {
  final List<String> expected = manifest == null
      ? (mapped.toList()..sort())
      : (manifest.where((path) => path.endsWith('.dart')).toList()..sort());
  if (expected.isEmpty) return (lcov: '', exitCode: 0, error: null);
  return (
    lcov: '',
    exitCode: 1,
    error:
        'no coverage for any instrumented Dart file; '
        'unmatched: ${expected.join(', ')}',
  );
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

/// The packages worth collecting from the VM.
///
/// Collecting function coverage asks the VM about every function of every
/// library it reports, which for the SDK, `package:test` and the rest of a
/// test's closure takes minutes. The report only has the files [uriMap] names
/// that the [manifest] (when there is one) lists, so only the `package:`
/// libraries of those files are asked for.
Set<String> packagesToCollect(
  Map<String, String> uriMap,
  Set<String>? manifest,
) {
  final packages = <String>{};
  for (final MapEntry<String, String> entry in uriMap.entries) {
    if (!entry.key.startsWith('package:')) continue;
    if (manifest != null && !manifest.contains(execPath(entry.value))) {
      continue;
    }
    packages.add(entry.key.substring(8).split('/').first);
  }
  return packages;
}

/// Whether the files to report include one that no package owns.
///
/// A collection filtered by package name only reports libraries that belong to
/// one. The test's own entry file, and any source outside a package's `lib/`,
/// is such a library without a package, so the collection must be left
/// unfiltered when the manifest (or, without one, the map) names one.
bool needsEveryLibrary(Map<String, String> uriMap, Set<String>? manifest) {
  final packagedPaths = <String>{
    for (final MapEntry<String, String> entry in uriMap.entries)
      if (entry.key.startsWith('package:')) execPath(entry.value),
  };
  for (final MapEntry<String, String> entry in uriMap.entries) {
    final String path = execPath(entry.value);
    if (manifest != null && !manifest.contains(path)) continue;
    if (!packagedPaths.contains(path)) return true;
  }
  return false;
}

/// The paths a `COVERAGE_MANIFEST` lists, as exec paths.
Set<String> parseManifest(Iterable<String> lines) => {
  for (final line in lines)
    if (line.trim().isNotEmpty) execPath(line),
};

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

/// Reads the coverage map `dart_test` wrote: a JSON object of URI to path.
Map<String, String> readUriMap(String path) => {
  for (final e in _readJsonObject(path, 'coverage map').entries)
    e.key: e.value as String,
};

Map<String, dynamic> _readJsonObject(String path, String what) {
  final Object? decoded;
  try {
    decoded = jsonDecode(File(path).readAsStringSync());
  } on FileSystemException catch (e) {
    throw CoverageFailure('cannot read the $what $path: ${e.message}');
  } on FormatException catch (e) {
    throw CoverageFailure('the $what $path is not JSON: ${e.message}');
  }
  if (decoded is! Map<String, dynamic>) {
    throw CoverageFailure('the $what $path is not a JSON object');
  }
  return decoded;
}

final RegExp _generatedExecPrefix = RegExp(
  '^bazel-out/[^/]+/(?:bin|genfiles)/',
);

String? _workspaceName(Map<String, String> env, String mapKey) {
  final String? fromEnv = env['TEST_WORKSPACE'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  final int slash = mapKey.indexOf('/');
  return slash > 0 ? mapKey.substring(0, slash) : null;
}

/// Maps an exec path to its Bazel runfiles key (`<workspace>/<short_path>` or
/// `<external_repo>/<path>`), or `null` when it cannot be formed.
String? execPathToRunfilesKey(String exec, String? workspace) {
  final String rel = execPath(exec).replaceFirst(_generatedExecPrefix, '');
  if (rel.startsWith('external/')) {
    return rel.substring('external/'.length);
  }
  if (workspace == null || workspace.isEmpty) return null;
  return '$workspace/$rel';
}

/// Where the file at [exec] is, or would be if the test had it, for a message:
/// beside the runfile [knownKey], which is at [knownPath]. With a runfiles
/// manifest that is a path under the exec root, and so is this.
String runfilePath(
  String exec,
  String? workspace,
  String knownKey,
  String knownPath,
) {
  final String known = File(knownPath).absolute.path.replaceAll(r'\', '/');
  final String? key = execPathToRunfilesKey(exec, workspace);
  if (key != null && known.endsWith('/$knownKey')) {
    return '${known.substring(0, known.length - knownKey.length)}$key';
  }
  final int execRoot = known.lastIndexOf('/bazel-out/');
  return execRoot < 0 ? exec : '${known.substring(0, execRoot)}/$exec';
}

String? _locateExecSource(
  String exec,
  String? workspace,
  String? Function(String) tryLocate,
) {
  final String? key = execPathToRunfilesKey(exec, workspace);
  if (key == null) return null;
  final String? located = tryLocate(key);
  if (located != null && File(located).existsSync()) {
    return File(located).absolute.path;
  }
  return null;
}

/// Resolves an exec path to a readable source file on disk for
/// `FileHitMaps.filterIgnored`, falling back from runfiles to the exec path
/// on disk and then any `file:` URI that mapped to it.
class _SourceResolver implements Resolver {
  _SourceResolver({
    required Map<String, List<String>> urisByPath,
    required String? Function(String execPath)? resolveSource,
  }) : _urisByPath = urisByPath,
       _resolveSource = resolveSource;

  final Map<String, List<String>> _urisByPath;
  final String? Function(String execPath)? _resolveSource;

  @override
  String? get packagesPath => null;

  @override
  String? get packagePath => null;

  @override
  String? get sdkRoot => null;

  @override
  List<String> get failed => const [];

  @override
  String? resolve(String scriptUri) {
    final String? located = _resolveSource?.call(scriptUri);
    if (located != null && File(located).existsSync()) return located;
    if (File(scriptUri).existsSync()) return scriptUri;
    for (final String rawUri in _urisByPath[scriptUri] ?? const <String>[]) {
      final Uri? uri = Uri.tryParse(rawUri);
      if (uri == null || uri.scheme != 'file' || uri.host.isNotEmpty) continue;
      try {
        final file = File.fromUri(uri);
        if (file.existsSync()) return file.path;
      } on FileSystemException {
        // Unreadable file URI path.
      }
    }
    return null;
  }

  @override
  String? resolveSymbolicLinks(String path) => path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A resolver that returns each source as it is: the keys of the hit maps are
/// already the workspace-relative paths [lcovFromCoverage] puts in `SF:`.
class _IdentityResolver implements Resolver {
  @override
  String? get packagesPath => null;

  @override
  String? get packagePath => null;

  @override
  String? get sdkRoot => null;

  @override
  List<String> get failed => const [];

  @override
  String? resolve(String scriptUri) => scriptUri;

  @override
  String? resolveSymbolicLinks(String path) => path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The map and manifest a collection is scoped and formatted by.
typedef CoverageInputs = ({Map<String, String> uriMap, Set<String>? manifest});

/// Reads the coverage map and, when Bazel gave one, the manifest.
CoverageInputs readCoverageInputs(CoverageConfig config) {
  final String? manifestPath = config.manifestPath;
  return (
    uriMap: readUriMap(config.uriMapPath),
    manifest: manifestPath == null
        ? null
        : parseManifest([
            ..._readManifest(manifestPath),
            if (config.generatedPath != null)
              ..._readManifest(config.generatedPath!),
          ]),
  );
}

/// The packages a collection is limited to; empty when it is not limited.
///
/// `collect` filters by package name. A source outside every package (the
/// test's own entry file, say) is only reported when the collection is left
/// unfiltered, and an empty set does that; the URI map and the manifest still
/// decide what reaches the report.
Set<String> collectionScope(CoverageInputs inputs) =>
    needsEveryLibrary(inputs.uriMap, inputs.manifest)
    ? <String>{}
    : packagesToCollect(inputs.uriMap, inputs.manifest);

/// Deletes the VM's service file: scratch the run no longer needs.
void removeServiceInfo(String path) {
  final file = File(path);
  try {
    if (file.existsSync()) file.deleteSync();
  } on FileSystemException {
    // Best effort: the report no longer depends on this file, and a failure
    // to remove it must not change the run's result.
  }
}

List<String> _readManifest(String path) {
  try {
    return File(path).readAsLinesSync();
  } on FileSystemException catch (e) {
    throw CoverageFailure('cannot read COVERAGE_MANIFEST $path: ${e.message}');
  }
}

/// Waits for the VM to publish the service URI it chose.
Future<Uri> awaitServiceUri(File info, Future<int> exited) async {
  var vmExited = false;
  unawaited(exited.then((_) => vmExited = true));
  final DateTime deadline = DateTime.now().add(_serviceUriTimeout);
  while (DateTime.now().isBefore(deadline)) {
    final Uri? uri = _readServiceUri(info);
    if (uri != null) return uri;
    if (vmExited) {
      throw CoverageFailure('the VM exited before it published a service URI');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  throw CoverageFailure(
    'the VM did not publish a service URI within $_serviceUriTimeout',
  );
}

Uri? _readServiceUri(File info) {
  if (!info.existsSync()) return null;
  try {
    final Object? decoded = jsonDecode(info.readAsStringSync());
    final Object? uri = decoded is Map<String, dynamic> ? decoded['uri'] : null;
    return uri is String ? Uri.parse(uri) : null;
  } on FormatException {
    // The VM is still writing the file: read it again.
    return null;
  }
}
