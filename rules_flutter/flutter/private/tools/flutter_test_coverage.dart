/// VM-service coverage collection for the `flutter_test` Bazel driver.
///
/// Reuses the same VM service JSON-RPC scaffolding the old `dart`-based
/// runner had, but pointed at flutter_tester instead of the Dart SDK binary.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'test_support.dart';

/// Early VM-service WebSocket connection warmed up with one `getVM` request
/// while the test suite loads.
///
/// Opening the connection and issuing the first `getVM` causes `flutter_tester`
/// to compile its VM service code concurrently with suite startup rather than
/// waiting after the last test finishes. Subscribes to no VM service streams so
/// running tests cannot observe side effects.
///
/// Any error from connecting or from the warm-up `getVM` is captured and
/// surfaced only when [collectCoverage] awaits the connection; if collection is
/// skipped (for example on an early tester exit), [close] cleans up any open
/// socket without raising an unhandled async error.
class CoverageConnection {
  /// Starts connecting to the VM service at [httpUri] and sends a single
  /// warm-up `getVM` request without waiting for it to finish.
  CoverageConnection.open(Uri httpUri) {
    _ready = _openSession(httpUri)
        .then<_OpenOutcome>(_OpenSuccess.new, onError: _OpenFailure.new)
        .whenComplete(() {
          _openDone = true;
        });
  }

  late final Future<_OpenOutcome> _ready;
  WebSocket? _ws;
  _VmServiceRpc? _rpc;
  bool _closed = false;
  bool _openDone = false;
  bool _closingTransport = false;
  Future<void>? _closeFuture;

  Future<_VmServiceRpc?> _openSession(Uri httpUri) async {
    _ws = await _connectVmServiceWebSocket(httpUri);
    var handedOff = false;
    try {
      if (_closed) return null;
      final rpc = _VmServiceRpc(_ws!);
      _rpc = rpc;
      await rpc.call('getVM');
      if (_closed) return null;
      handedOff = true;
      return rpc;
    } finally {
      if (!handedOff) {
        await _closeTransport();
      }
    }
  }

  Future<_VmServiceRpc> _readyRpc() async {
    if (_closed) {
      throw StateError('VM service coverage connection is closed');
    }
    final _OpenOutcome outcome = await _ready;
    if (_closed) {
      throw StateError('VM service coverage connection is closed');
    }
    switch (outcome) {
      case _OpenFailure(:final error, :final stackTrace):
        Error.throwWithStackTrace(error, stackTrace);
      case _OpenSuccess(:final rpc):
        if (rpc == null) {
          throw StateError('VM service coverage connection is closed');
        }
        return rpc;
    }
  }

  /// Closes any open WebSocket and RPC listener, cancelling an in-flight
  /// warm-up cleanly. Safe to call multiple times.
  Future<void> close() => _closeFuture ??= _doClose();

  Future<void> _doClose() async {
    _closed = true;
    final bool shouldAwaitReady = _ws != null || _openDone;
    await _closeTransport();
    if (shouldAwaitReady) {
      await _ready;
    }
  }

  Future<void> _closeTransport() async {
    if (_closingTransport || (_rpc == null && _ws == null)) return;
    _closingTransport = true;
    final _VmServiceRpc? rpc = _rpc;
    _rpc = null;
    // Fail pending RPCs before closing the WebSocket so callers unwind
    // immediately, but keep the stream subscription alive until after
    // `ws.close()` so `dart:io` can read the peer's close-ack frame.
    rpc?.abort();
    if (_ws != null) {
      try {
        await _ws!.close();
      } on IOException catch (_) {
        // Best-effort close on an already-closed or broken peer socket.
      }
      _ws = null;
    }
    await rpc?.close();
  }
}

sealed class _OpenOutcome {
  const _OpenOutcome();
}

final class _OpenSuccess extends _OpenOutcome {
  const _OpenSuccess(this.rpc);

  final _VmServiceRpc? rpc;
}

final class _OpenFailure extends _OpenOutcome {
  const _OpenFailure(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

/// Collects an LCOV report from every isolate the VM service lists.
///
/// Public so `flutter_test_runner_test.dart` can drive it against a fake VM
/// service; the only other caller is the test runner, which calls it once
/// the suite has run and before the tester is told to close.
///
/// Every failure propagates. The caller turns one into `failed to collect
/// coverage: …` and exits non-zero, which is the only honest answer available:
/// a report missing an isolate — or missing one file within an isolate — is
/// indistinguishable from a complete one once written, so a run that drops
/// part of its coverage reads as a run that simply exercised less code. That
/// sends someone to write tests that already exist, or passes a coverage bar
/// that was never actually met.
///
/// Per-isolate failures must not be swallowed. A bare catch cannot tell an
/// exited isolate from anything else, so it equally hides every RPC error and
/// every `TypeError` thrown by
/// [_formatLcov] casting a malformed report. And the scenario it named does
/// not arise here: collection runs before the suite is told to close, so the
/// isolates `getVM` just listed are alive by construction — measured at one
/// isolate, collected without error, on the `hello_coverage_test` path that is
/// the only coverage run in the repo.
///
/// [libraries] scopes the request: URI prefixes passed to the VM as
/// `libraryFilters`, so only the test's own code is compiled and reported. An
/// empty list sends no filter and collects every library the VM can see.
///
/// When [checkIgnoredLines] is true (the default), lines and files excluded by
/// `// coverage:ignore-line`, `// coverage:ignore-start`/`// coverage:ignore-end`,
/// and `// coverage:ignore-file` are omitted when the source file can be read
/// via [resolveSource] or a `file:` URI; an unreadable file falls back to
/// keeping all hits, and an unbalanced ignore directive throws
/// [FormatException].
///
/// When [connection] is provided, waits for its early connect and warm-up
/// `getVM` (surfacing any captured error), then issues a fresh `getVM` so the
/// isolate list reflects the finished suite, and closes [connection] on exit.
///
/// When [uriMap] is provided, script URIs are resolved to workspace-relative or
/// `bazel-out/...` exec paths, unmapped scripts (such as the Flutter framework
/// and bootstrap) are dropped, and [manifest] (when non-null) keeps only the
/// instrumented exec paths.
Future<String> collectCoverage(
  Uri httpUri,
  List<String> libraries, {
  CoverageConnection? connection,
  bool checkIgnoredLines = true,
  SourceFileResolver? resolveSource,
  Map<String, String>? uriMap,
  Set<String>? manifest,
}) async => (await collectCoverageResult(
  httpUri,
  libraries,
  connection: connection,
  checkIgnoredLines: checkIgnoredLines,
  resolveSource: resolveSource,
  uriMap: uriMap,
  manifest: manifest,
)).lcov;

/// A 1-based inclusive range of line numbers excluded by `// coverage:ignore-*`.
typedef IgnoredLineRange = ({int start, int end});

/// Resolves a VM script URI or exec path to a readable source file path on disk,
/// or `null`.
typedef SourceFileResolver = String? Function(String scriptOrExec);

/// Outcome of coverage collection: rendered LCOV text and whether the VM
/// reported any coverable lines before `// coverage:ignore-*` filtering.
typedef CoverageResult = ({String lcov, bool hadRecords});

/// Like [collectCoverage], also returning whether the VM reported any
/// coverable lines before ignore filtering so an all-ignored suite is
/// distinguished from a run that collected no coverage at all.
Future<CoverageResult> collectCoverageResult(
  Uri httpUri,
  List<String> libraries, {
  CoverageConnection? connection,
  bool checkIgnoredLines = true,
  SourceFileResolver? resolveSource,
  Map<String, String>? uriMap,
  Set<String>? manifest,
}) async {
  if (uriMap != null && hasEmptyCoverageScope(uriMap, manifest)) {
    await connection?.close();
    return (lcov: '', hadRecords: true);
  }
  if (connection != null) {
    try {
      final _VmServiceRpc rpc = await connection._readyRpc();
      return await _collectWithRpc(
        rpc,
        libraries,
        checkIgnoredLines: checkIgnoredLines,
        resolveSource: resolveSource,
        uriMap: uriMap,
        manifest: manifest,
      );
    } finally {
      await connection.close();
    }
  }
  final WebSocket ws = await _connectVmServiceWebSocket(httpUri);
  final rpc = _VmServiceRpc(ws);
  try {
    return await _collectWithRpc(
      rpc,
      libraries,
      checkIgnoredLines: checkIgnoredLines,
      resolveSource: resolveSource,
      uriMap: uriMap,
      manifest: manifest,
    );
  } finally {
    rpc.abort();
    await teardownQuietly(ws.close);
    await rpc.close();
  }
}

Future<CoverageResult> _collectWithRpc(
  _VmServiceRpc rpc,
  List<String> libraries, {
  required bool checkIgnoredLines,
  required SourceFileResolver? resolveSource,
  Map<String, String>? uriMap,
  Set<String>? manifest,
}) async {
  if (uriMap != null && hasEmptyCoverageScope(uriMap, manifest)) {
    return (lcov: '', hadRecords: true);
  }
  final Map<String, dynamic> vm = await rpc.call('getVM');
  final List<dynamic> isolates = (vm['isolates'] as List?) ?? const [];
  final ignoredCache = <String, List<IgnoredLineRange>?>{};
  if (uriMap != null) {
    final paths = ExecPaths(uriMap);
    final byPath = <String, Map<int, int>>{};
    final urisByPath = <String, Set<String>>{};
    for (final iso in isolates) {
      final id = (iso as Map)['id'] as String;
      final Map<String, dynamic> report = await rpc.call('getSourceReport', {
        'isolateId': id,
        'reports': const ['Coverage'],
        'forceCompile': true,
        'reportLines': true,
        if (libraries.isNotEmpty) 'libraryFilters': libraries,
      });
      _accumulateMappedReport(report, paths, manifest, byPath, urisByPath);
    }
    return _renderMappedReports(
      byPath,
      urisByPath,
      checkIgnoredLines: checkIgnoredLines,
      resolveSource: resolveSource,
      ignoredLinesCache: ignoredCache,
    );
  }
  final lines = <String>[];
  var hadRecords = false;
  for (final iso in isolates) {
    final id = (iso as Map)['id'] as String;
    final Map<String, dynamic> report = await rpc.call('getSourceReport', {
      'isolateId': id,
      'reports': const ['Coverage'],
      'forceCompile': true,
      'reportLines': true,
      if (libraries.isNotEmpty) 'libraryFilters': libraries,
    });
    if (_formatLcov(
      report,
      lines,
      checkIgnoredLines: checkIgnoredLines,
      resolveSource: resolveSource,
      ignoredLinesCache: ignoredCache,
    )) {
      hadRecords = true;
    }
  }
  return (lcov: lines.join('\n'), hadRecords: hadRecords);
}

Future<WebSocket> _connectVmServiceWebSocket(Uri httpUri) {
  final Uri wsUri = httpUri.replace(
    scheme: httpUri.scheme == 'https' ? 'wss' : 'ws',
    path: '${httpUri.path}ws',
  );
  return WebSocket.connect(wsUri.toString());
}

class _VmServiceRpc {
  _VmServiceRpc(this._ws) {
    _sub = _ws.listen(
      _onMessage,
      onError: (Object error, StackTrace stackTrace) {
        _terminalError ??= error;
        _terminalStackTrace ??= stackTrace;
        _failPending(error, stackTrace);
      },
      onDone: () {
        _terminalError ??= const WebSocketException(
          'VM service connection closed',
        );
        _terminalStackTrace ??= StackTrace.current;
        _failPending(_terminalError!, _terminalStackTrace);
      },
      cancelOnError: true,
    );
  }

  final WebSocket _ws;
  late final StreamSubscription<dynamic> _sub;
  final _pending = <String, Completer<Map<String, dynamic>>>{};
  int _id = 1;
  bool _closed = false;
  Object? _terminalError;
  StackTrace? _terminalStackTrace;

  void _onMessage(dynamic raw) {
    final m = json.decode(raw as String) as Map<String, dynamic>;
    final id = m['id']?.toString();
    if (id != null) {
      _pending.remove(id)?.complete(m);
    }
  }

  void _failPending(Object error, [StackTrace? stackTrace]) {
    if (_pending.isEmpty) return;
    final List<Completer<Map<String, dynamic>>> pending = _pending.values
        .toList();
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) {
        c.completeError(error, stackTrace);
      }
    }
  }

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    if (_terminalError != null) {
      Error.throwWithStackTrace(
        _terminalError!,
        _terminalStackTrace ?? StackTrace.current,
      );
    }
    if (_closed) {
      throw StateError('VM service connection closed before $method');
    }
    final id = '${_id++}';
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    var sent = false;
    try {
      _ws.add(
        json.encode({
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          if (params != null) 'params': params,
        }),
      );
      sent = true;
    } finally {
      if (!sent) _pending.remove(id);
    }
    final Map<String, dynamic> response = await c.future;
    if (response.containsKey('error')) {
      throw StateError('VM service error on $method: ${response['error']}');
    }
    return response['result'] as Map<String, dynamic>;
  }

  void abort() {
    _closed = true;
    _failPending(StateError('VM service connection closed'));
  }

  Future<void> close() async {
    abort();
    await _sub.cancel();
  }
}

/// Formats a single VM `getSourceReport` result into LCOV text, honouring
/// `// coverage:ignore-*` directives when [checkIgnoredLines] is true.
///
/// When [uriMap] is provided, maps script URIs to exec paths, drops unmapped
/// scripts, filters by [manifest] when non-null, and merges duplicate URIs
/// resolving to the same exec path.
///
/// Public so unit tests can exercise ignore-comment filtering directly against
/// synthetic source reports without spawning a WebSocket server.
CoverageResult formatSourceReportLcov(
  Map<String, dynamic> report, {
  bool checkIgnoredLines = true,
  SourceFileResolver? resolveSource,
  Map<String, List<IgnoredLineRange>?>? ignoredLinesCache,
  Map<String, String>? uriMap,
  Set<String>? manifest,
}) {
  if (uriMap != null) {
    if (hasEmptyCoverageScope(uriMap, manifest)) {
      return (lcov: '', hadRecords: true);
    }
    final byPath = <String, Map<int, int>>{};
    final urisByPath = <String, Set<String>>{};
    _accumulateMappedReport(
      report,
      ExecPaths(uriMap),
      manifest,
      byPath,
      urisByPath,
    );
    return _renderMappedReports(
      byPath,
      urisByPath,
      checkIgnoredLines: checkIgnoredLines,
      resolveSource: resolveSource,
      ignoredLinesCache: ignoredLinesCache,
    );
  }
  final lines = <String>[];
  final bool hadRecords = _formatLcov(
    report,
    lines,
    checkIgnoredLines: checkIgnoredLines,
    resolveSource: resolveSource,
    ignoredLinesCache: ignoredLinesCache,
  );
  return (lcov: lines.join('\n'), hadRecords: hadRecords);
}

bool _formatLcov(
  Map<String, dynamic> report,
  List<String> lines, {
  bool checkIgnoredLines = true,
  SourceFileResolver? resolveSource,
  Map<String, List<IgnoredLineRange>?>? ignoredLinesCache,
}) {
  final List<dynamic> scripts = (report['scripts'] as List?) ?? const [];
  final List<dynamic> ranges = (report['ranges'] as List?) ?? const [];

  final scriptUris = <int, String>{};
  for (var i = 0; i < scripts.length; i++) {
    final Map<String, dynamic> s = (scripts[i] as Map).cast<String, dynamic>();
    scriptUris[i] = s['uri'] as String;
  }

  final perScript = <int, Map<int, int>>{};
  _accumulateLineCoverage(ranges, scriptUris, perScript);

  final Map<String, List<IgnoredLineRange>?> cache =
      ignoredLinesCache ?? <String, List<IgnoredLineRange>?>{};
  var hadRecords = false;
  for (final MapEntry<int, Map<int, int>> entry in perScript.entries) {
    if (entry.value.isEmpty) continue;
    hadRecords = true;
    final String uri = scriptUris[entry.key]!;
    Map<int, int> lineHits = entry.value;
    if (checkIgnoredLines) {
      final List<IgnoredLineRange>? ignored;
      if (cache.containsKey(uri)) {
        ignored = cache[uri];
      } else {
        ignored = _ignoredLinesForUri(uri, resolveSource);
        cache[uri] = ignored;
      }
      if (ignored == null) continue;
      if (ignored.isNotEmpty) {
        lineHits = <int, int>{
          for (final MapEntry<int, int> lh in lineHits.entries)
            if (!isLineIgnored(ignored, lh.key)) lh.key: lh.value,
        };
      }
    }
    _renderScriptCoverage(uri, lineHits, lines);
  }
  return hadRecords;
}

final RegExp _multiLineIgnoreStart = RegExp(
  r'//\s*coverage:ignore-start[\w\d\s]*$',
);
final RegExp _multiLineIgnoreEnd = RegExp(
  r'//\s*coverage:ignore-end[\w\d\s]*$',
);
final RegExp _singleLineIgnore = RegExp(
  r'//\s*coverage:ignore-line[\w\d\s]*$',
);
final RegExp _ignoreFile = RegExp(r'//\s*coverage:ignore-file[\w\d\s]*$');

/// Parses `// coverage:ignore-*` directives in [lines] from [filePath], matching
/// `package:coverage`'s `getIgnoredLines` semantics.
///
/// Returns `null` when `// coverage:ignore-file` appears anywhere in [lines]
/// (even if `ignore-start`/`ignore-end` is unbalanced). Otherwise returns sorted,
/// non-overlapping 1-based inclusive line ranges, throwing [FormatException]
/// if `coverage:ignore-start` / `coverage:ignore-end` directives are unbalanced.
List<IgnoredLineRange>? parseIgnoredLines(
  String filePath,
  List<String> lines,
) {
  final ignoredLines = <IgnoredLineRange>[];
  FormatException? err;
  var i = 0;
  while (i < lines.length) {
    if (lines[i].contains(_ignoreFile)) return null;

    if (lines[i].contains(_multiLineIgnoreEnd)) {
      err ??= FormatException(
        'unmatched coverage:ignore-end found at $filePath:${i + 1}',
      );
    }

    if (lines[i].contains(_singleLineIgnore)) {
      ignoredLines.add((start: i + 1, end: i + 1));
    }

    if (lines[i].contains(_multiLineIgnoreStart)) {
      final start = i;
      var isUnmatched = true;
      ++i;
      while (i < lines.length) {
        if (lines[i].contains(_ignoreFile)) return null;
        if (lines[i].contains(_multiLineIgnoreStart)) {
          err ??= FormatException(
            'coverage:ignore-start found at $filePath:${i + 1}'
            ' before previous coverage:ignore-start ended',
          );
          break;
        }
        if (lines[i].contains(_multiLineIgnoreEnd)) {
          ignoredLines.add((start: start + 1, end: i + 1));
          isUnmatched = false;
          break;
        }
        ++i;
      }
      if (isUnmatched) {
        err ??= FormatException(
          'coverage:ignore-start found at $filePath:${start + 1}'
          ' has no matching coverage:ignore-end',
        );
      }
    }
    ++i;
  }

  if (err != null) throw err;
  return ignoredLines;
}

/// Whether 1-based [line] falls within any sorted range in [ranges].
bool isLineIgnored(List<IgnoredLineRange> ranges, int line) {
  if (ranges.isEmpty || ranges[0].start > line) return false;
  var lo = 0;
  int hi = ranges.length;
  while (lo < hi - 1) {
    final int mid = lo + (hi - lo) ~/ 2;
    if (ranges[mid].start <= line) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return ranges[lo].end >= line;
}

/// Resolves [scriptUri] (`package:`, `org-dartlang-app:`, or `file:`) to a
/// readable source file path via [tryLocate] and [packageRoots], or `null`.
String? resolveSourcePath(
  String scriptUri, {
  required String? workspace,
  required Map<String, String> packageRoots,
  required String? Function(String key) tryLocate,
}) {
  final Uri? uri = Uri.tryParse(scriptUri);
  if (uri == null) return null;

  if (uri.scheme == 'file') {
    return _existingFileUriPath(uri);
  }

  if (uri.scheme == 'org-dartlang-app') {
    String rel = uri.path;
    while (rel.startsWith('/')) {
      rel = rel.substring(1);
    }
    if (rel.isEmpty) return null;
    final String? key = rel.startsWith('external/')
        ? rel.substring('external/'.length)
        : (workspace != null && workspace.isNotEmpty
              ? '$workspace/$rel'
              : null);
    if (key != null) {
      final String? located = tryLocate(key);
      if (located != null && File(located).existsSync()) return located;
    }
    if (File(rel).existsSync()) return rel;
    return null;
  }

  if (uri.scheme == 'package' && uri.pathSegments.length >= 2) {
    final String pkg = uri.pathSegments.first;
    final String rest = uri.pathSegments.sublist(1).join('/');
    final String? libRoot = packageRoots[pkg];
    if (libRoot == null) return null;
    final String? key;
    if (libRoot.startsWith('../')) {
      key = '${libRoot.substring(3)}/lib/$rest';
    } else if (workspace != null && workspace.isNotEmpty) {
      key = libRoot.isEmpty
          ? '$workspace/lib/$rest'
          : '$workspace/$libRoot/lib/$rest';
    } else {
      key = null;
    }
    if (key != null) {
      final String? located = tryLocate(key);
      if (located != null && File(located).existsSync()) return located;
    }
    final rel = libRoot.isEmpty ? 'lib/$rest' : '$libRoot/lib/$rest';
    if (File(rel).existsSync()) return rel;
  }
  return null;
}

List<IgnoredLineRange>? _ignoredLinesForUri(
  String scriptUri,
  SourceFileResolver? resolveSource,
) => _readIgnoredLines(_resolveReadablePath(scriptUri, resolveSource));

List<IgnoredLineRange>? _ignoredLinesForPath(
  String exec,
  Set<String> uris,
  SourceFileResolver? resolveSource,
) => _readIgnoredLines(_resolveReadableExecPath(exec, uris, resolveSource));

List<IgnoredLineRange>? _readIgnoredLines(String? path) {
  if (path == null) return const <IgnoredLineRange>[];
  final List<String> lines;
  try {
    lines = File(path).readAsLinesSync();
  } on FileSystemException {
    return const <IgnoredLineRange>[];
  }
  return parseIgnoredLines(path, lines);
}

String? _resolveReadablePath(
  String scriptUri,
  SourceFileResolver? resolveSource,
) {
  final String? resolved = resolveSource?.call(scriptUri);
  if (resolved != null && File(resolved).existsSync()) return resolved;
  final Uri? uri = Uri.tryParse(scriptUri);
  if (uri == null || uri.scheme != 'file') return null;
  return _existingFileUriPath(uri);
}

String? _resolveReadableExecPath(
  String exec,
  Set<String> uris,
  SourceFileResolver? resolveSource,
) {
  final String? resolved = resolveSource?.call(exec);
  if (resolved != null && File(resolved).existsSync()) return resolved;
  if (File(exec).existsSync()) return exec;
  for (final rawUri in uris) {
    final Uri? uri = Uri.tryParse(rawUri);
    if (uri == null || uri.scheme != 'file') continue;
    final String? existing = _existingFileUriPath(uri);
    if (existing != null) return existing;
  }
  return null;
}

String? _existingFileUriPath(Uri uri) {
  if (uri.host.isNotEmpty) return null;
  try {
    final file = File.fromUri(uri);
    if (file.existsSync()) return file.path;
  } on FileSystemException {
    return null;
  }
  return null;
}

/// Normalizes a path to a Bazel exec path: forward slashes, no leading `./`,
/// and `../repo` rewritten to `external/repo`.
String execPath(String path) {
  String out = path.trim().replaceAll(r'\', '/');
  while (out.startsWith('./')) {
    out = out.substring(2);
  }
  return out.startsWith('../') ? 'external/${out.substring(3)}' : out;
}

/// Parses `COVERAGE_MANIFEST` or `RULES_DART_COVERAGE_GENERATED` lines into
/// normalized exec paths.
Set<String> parseManifest(Iterable<String> lines) => <String>{
  for (final String line in lines)
    if (line.trim().isNotEmpty) execPath(line),
};

/// Reads the JSON coverage map written by `write_coverage_map`.
///
/// Throws [FormatException] when the file cannot be read or is not a JSON
/// string-to-string object.
Map<String, String> readUriMap(String path) {
  final Object? decoded;
  try {
    decoded = json.decode(File(path).readAsStringSync());
  } on FileSystemException catch (e) {
    throw FormatException(
      'cannot read RULES_DART_COVERAGE_MAP $path: ${e.message}',
    );
  } on FormatException catch (e) {
    throw FormatException(
      'RULES_DART_COVERAGE_MAP $path is not JSON: ${e.message}',
    );
  }
  if (decoded is! Map<String, dynamic>) {
    throw FormatException('RULES_DART_COVERAGE_MAP $path is not a JSON object');
  }
  final result = <String, String>{};
  for (final MapEntry<String, dynamic> entry in decoded.entries) {
    final Object? value = entry.value;
    if (value is! String) {
      throw FormatException(
        'RULES_DART_COVERAGE_MAP $path has non-string value for ${entry.key}',
      );
    }
    result[entry.key] = value;
  }
  return result;
}

final RegExp _generatedExecPrefix = RegExp(
  '^bazel-out/[^/]+/(?:bin|genfiles)/',
);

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

/// The exec paths of a coverage map, and how a reported URI finds one.
class ExecPaths {
  /// Builds an exec-path resolver from [uriMap].
  ExecPaths(Map<String, String> uriMap)
    : _byUri = <String, String>{
        for (final MapEntry<String, String> e in uriMap.entries)
          e.key: execPath(e.value),
      } {
    final suffixes = <String, String>{
      for (final MapEntry<String, String> e in _byUri.entries) e.value: e.value,
      // A key with no URI scheme is a staged path the VM may report via `file://`.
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

typedef _CollectionScope = ({List<String> filters, bool needsUnfiltered});

_CollectionScope _computeCollectionScope(
  Map<String, String> uriMap,
  Set<String>? manifest,
) {
  if (manifest != null &&
      !manifest.any((String path) => path.endsWith('.dart'))) {
    return (filters: const <String>[], needsUnfiltered: false);
  }
  final packagedPaths = <String>{
    for (final MapEntry<String, String> e in uriMap.entries)
      if (e.key.startsWith('package:')) execPath(e.value),
  };
  final filters = <String>{};
  final scopedUnpackaged = <String>{};
  final schemelessUnpackaged = <String>{};
  for (final MapEntry<String, String> e in uriMap.entries) {
    final String exec = execPath(e.value);
    if (manifest != null && !manifest.contains(exec)) continue;
    final String uri = e.key;
    if (uri.startsWith('package:')) {
      final String pkg = uri.substring(8).split('/').first;
      if (pkg.isNotEmpty) filters.add('package:$pkg/');
    } else if (!packagedPaths.contains(exec)) {
      if (uri.contains(':')) {
        filters.add(uri);
        scopedUnpackaged.add(exec);
      } else {
        schemelessUnpackaged.add(exec);
      }
    }
  }
  final bool needsUnfiltered = schemelessUnpackaged.any(
    (String p) => !scopedUnpackaged.contains(p),
  );
  if (needsUnfiltered) {
    return (filters: const <String>[], needsUnfiltered: true);
  }
  return (filters: filters.toList()..sort(), needsUnfiltered: false);
}

/// Computes `getSourceReport` `libraryFilters` from [uriMap] and optional
/// [manifest].
///
/// Emits `'package:<name>/'` for in-scope packaged libraries and exact
/// multi-root URIs (such as `org-dartlang-app:///...`) for in-scope files that
/// have no `package:` entry. Returns an empty list (unfiltered `getSourceReport`)
/// when an in-scope file has only schemeless path entries in [uriMap], or when
/// no entries are in scope (check [hasEmptyCoverageScope] to distinguish).
List<String> collectionScopeFromMap(
  Map<String, String> uriMap,
  Set<String>? manifest,
) => _computeCollectionScope(uriMap, manifest).filters;

/// Whether [uriMap] and [manifest] leave zero in-scope Dart files to collect,
/// excluding the legacy `schemelessUnpackaged` unfiltered fallback.
bool hasEmptyCoverageScope(
  Map<String, String> uriMap,
  Set<String>? manifest,
) {
  final _CollectionScope scope = _computeCollectionScope(uriMap, manifest);
  return scope.filters.isEmpty && !scope.needsUnfiltered;
}

void _accumulateMappedReport(
  Map<String, dynamic> report,
  ExecPaths paths,
  Set<String>? manifest,
  Map<String, Map<int, int>> byPath,
  Map<String, Set<String>> urisByPath,
) {
  final List<dynamic> scripts = (report['scripts'] as List?) ?? const [];
  final List<dynamic> ranges = (report['ranges'] as List?) ?? const [];

  final scriptUris = <int, String>{};
  for (var i = 0; i < scripts.length; i++) {
    final Map<String, dynamic> s = (scripts[i] as Map).cast<String, dynamic>();
    scriptUris[i] = s['uri'] as String;
  }

  final perScript = <int, Map<int, int>>{};
  _accumulateLineCoverage(ranges, scriptUris, perScript);

  for (final MapEntry<int, Map<int, int>> entry in perScript.entries) {
    if (entry.value.isEmpty) continue;
    final String uri = scriptUris[entry.key]!;
    final String? path = paths.resolve(uri);
    if (path == null) continue;
    if (manifest != null && !manifest.contains(path)) continue;
    urisByPath.putIfAbsent(path, () => <String>{}).add(uri);
    final Map<int, int> lineHits = byPath.putIfAbsent(path, () => <int, int>{});
    for (final MapEntry<int, int> lh in entry.value.entries) {
      if (lh.value > 0) {
        lineHits[lh.key] = (lineHits[lh.key] ?? 0) + lh.value;
      } else {
        lineHits.putIfAbsent(lh.key, () => 0);
      }
    }
  }
}

CoverageResult _renderMappedReports(
  Map<String, Map<int, int>> byPath,
  Map<String, Set<String>> urisByPath, {
  required bool checkIgnoredLines,
  required SourceFileResolver? resolveSource,
  Map<String, List<IgnoredLineRange>?>? ignoredLinesCache,
}) {
  final lines = <String>[];
  final Map<String, List<IgnoredLineRange>?> cache =
      ignoredLinesCache ?? <String, List<IgnoredLineRange>?>{};
  var hadRecords = false;
  for (final String path in byPath.keys.toList()..sort()) {
    Map<int, int> lineHits = byPath[path]!;
    if (lineHits.isEmpty) continue;
    hadRecords = true;
    if (checkIgnoredLines) {
      final List<IgnoredLineRange>? ignored;
      if (cache.containsKey(path)) {
        ignored = cache[path];
      } else {
        ignored = _ignoredLinesForPath(
          path,
          urisByPath[path] ?? const <String>{},
          resolveSource,
        );
        cache[path] = ignored;
      }
      if (ignored == null) continue;
      if (ignored.isNotEmpty) {
        lineHits = <int, int>{
          for (final MapEntry<int, int> lh in lineHits.entries)
            if (!isLineIgnored(ignored, lh.key)) lh.key: lh.value,
        };
      }
    }
    _renderLcovRecord(path, lineHits, lines);
  }
  return (lcov: lines.join('\n'), hadRecords: hadRecords);
}

/// Folds a source report's line hits and misses per script across ranges,
/// skipping `dart:` SDK scripts (which carry no user code to attribute) and
/// non-positive line numbers.
void _accumulateLineCoverage(
  List<dynamic> ranges,
  Map<int, String> scriptUris,
  Map<int, Map<int, int>> perScript,
) {
  for (final range in ranges) {
    final scriptIndex = (range as Map)['scriptIndex'] as int?;
    if (scriptIndex == null) continue;
    final String? uri = scriptUris[scriptIndex];
    if (uri == null || uri.startsWith('dart:')) continue;
    final Map<String, dynamic>? coverage = (range['coverage'] as Map?)
        ?.cast<String, dynamic>();
    if (coverage == null) continue;
    final Map<int, int> lineHits = perScript.putIfAbsent(
      scriptIndex,
      () => <int, int>{},
    );
    for (final int line
        in (coverage['hits'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      lineHits[line] = (lineHits[line] ?? 0) + 1;
    }
    for (final int line
        in (coverage['misses'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      lineHits.putIfAbsent(line, () => 0);
    }
  }
}

/// Appends one script's LCOV record from its accumulated line hit counts,
/// skipping scripts with no coverable lines.
void _renderScriptCoverage(
  String uri,
  Map<int, int> lineHits,
  List<String> lines,
) {
  if (lineHits.isEmpty) return;

  final String path = uri.startsWith('file://')
      ? Uri.parse(uri).toFilePath()
      : uri;

  _renderLcovRecord(path, lineHits, lines);
}

void _renderLcovRecord(
  String path,
  Map<int, int> lineHits,
  List<String> lines,
) {
  if (lineHits.isEmpty) return;
  lines.add('SF:$path');
  final List<MapEntry<int, int>> sorted = lineHits.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  for (final lh in sorted) {
    lines.add('DA:${lh.key},${lh.value}');
  }
  lines.add('end_of_record');
}
