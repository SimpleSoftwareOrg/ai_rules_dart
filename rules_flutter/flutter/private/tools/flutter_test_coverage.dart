/// VM-service coverage collection for the `flutter_test` Bazel driver.
///
/// Reuses the same VM service JSON-RPC scaffolding the old `dart`-based
/// runner had, but pointed at flutter_tester instead of the Dart SDK binary.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'coverage_lcov.dart';
import 'test_support.dart';

export 'coverage_lcov.dart'
    show ExecPaths, LcovFile, execPath, formatLcov, parseManifest;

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
/// [_collectReportFiles] casting a malformed report. And the scenario it named does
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
/// and `// coverage:ignore-file` are omitted when [ignores] has the file, or when
/// it can be read via [resolveSource] or a `file:` URI; an unreadable file falls
/// back to keeping all hits, and an unbalanced ignore directive throws
/// [FormatException].
///
/// When [connection] is provided, waits for its early connect and warm-up
/// `getVM` (surfacing any captured error), then issues a fresh `getVM` so the
/// isolate list reflects the finished suite, and closes [connection] on exit.
///
/// When [branchCoverage] is true, the VM records branch coverage too and the
/// report carries `BRDA`, `BRF` and `BRH` records.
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
  IgnoreComments? ignores,
  Map<String, String>? uriMap,
  Set<String>? manifest,
  bool branchCoverage = false,
}) async => (await collectCoverageResult(
  httpUri,
  libraries,
  connection: connection,
  checkIgnoredLines: checkIgnoredLines,
  resolveSource: resolveSource,
  ignores: ignores,
  uriMap: uriMap,
  manifest: manifest,
  branchCoverage: branchCoverage,
)).lcov;

/// A 1-based inclusive range of line numbers excluded by `// coverage:ignore-*`.
typedef IgnoredLineRange = ({int start, int end});

/// Resolves a VM script URI or exec path to a readable source file path on disk,
/// or `null`.
typedef SourceFileResolver = String? Function(String scriptOrExec);

/// The `// coverage:ignore-*` lines of the file at an exec path, by number from
/// 1, and the path a message names it by; `null` when the build found none. The
/// lines are `null` when the build did not read the file, because no kernel it
/// knows of holds it.
typedef IgnoreComments =
    ({String shownPath, Map<int, String>? lines})? Function(
      String execPath,
    );

/// Outcome of coverage collection: rendered LCOV text, whether the VM
/// reported any coverable lines before `// coverage:ignore-*` filtering,
/// whether any isolate had a loaded library matching the coverage scope, and
/// whether such a library has a function that the VM counts.
///
/// When `hadRecords` is false, `hadMatchingLibrary` and `hadFunctions` separate
/// a real failure, where both are true, from a test that loaded nothing to
/// cover. Both are true when the check was not run (such as
/// [formatSourceReportLcov]) or when the VM did not say.
typedef CoverageResult = ({
  String lcov,
  bool hadRecords,
  bool hadMatchingLibrary,
  bool hadFunctions,
});

/// Like [collectCoverage], also returning whether the VM reported any
/// coverable lines before ignore filtering so an all-ignored suite is
/// distinguished from a run that collected no coverage at all.
Future<CoverageResult> collectCoverageResult(
  Uri httpUri,
  List<String> libraries, {
  CoverageConnection? connection,
  bool checkIgnoredLines = true,
  SourceFileResolver? resolveSource,
  IgnoreComments? ignores,
  Map<String, String>? uriMap,
  Set<String>? manifest,
  bool branchCoverage = false,
}) async {
  if (uriMap != null && hasEmptyCoverageScope(uriMap, manifest)) {
    await connection?.close();
    return (
      lcov: '',
      hadRecords: true,
      hadMatchingLibrary: false,
      hadFunctions: false,
    );
  }
  if (connection != null) {
    try {
      final _VmServiceRpc rpc = await connection._readyRpc();
      return await _collectWithRpc(
        rpc,
        libraries,
        checkIgnoredLines: checkIgnoredLines,
        resolveSource: resolveSource,
        ignores: ignores,
        uriMap: uriMap,
        manifest: manifest,
        branchCoverage: branchCoverage,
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
      ignores: ignores,
      uriMap: uriMap,
      manifest: manifest,
      branchCoverage: branchCoverage,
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
  required IgnoreComments? ignores,
  Map<String, String>? uriMap,
  Set<String>? manifest,
  bool branchCoverage = false,
}) async {
  if (uriMap != null && hasEmptyCoverageScope(uriMap, manifest)) {
    return (
      lcov: '',
      hadRecords: true,
      hadMatchingLibrary: false,
      hadFunctions: false,
    );
  }
  final ExecPaths? paths = uriMap == null ? null : ExecPaths(uriMap);
  bool isCollectible(String uri) =>
      _isCollectibleUri(uri, paths: paths, manifest: manifest);
  final Map<String, dynamic> vm = await rpc.call('getVM');
  final List<dynamic> isolates = (vm['isolates'] as List?) ?? const [];
  final ignoredCache = <String, List<IgnoredLineRange>?>{};
  final allFiles = <String, LcovFile>{};
  for (final iso in isolates) {
    final id = (iso as Map)['id'] as String;
    final Map<String, dynamic> report = await rpc.call('getSourceReport', {
      'isolateId': id,
      'reports': ['Coverage', if (branchCoverage) 'BranchCoverage'],
      'forceCompile': true,
      'reportLines': true,
      if (libraries.isNotEmpty) 'libraryFilters': libraries,
    });
    final Map<String, LcovFile> files = _collectReportFiles(
      report,
      functionCoverage: true,
      readBranchCoverage: branchCoverage,
      initializeBranchCoverage: branchCoverage,
    );
    await _addFunctionsForReport(
      rpc,
      id,
      report,
      files,
      isCollectible: isCollectible,
    );
    _mergeFiles(allFiles, files);
  }
  final ({Map<String, LcovFile> files, Map<String, Set<String>> urisByPath})
  resolved = _resolveAndMergeFiles(
    allFiles,
    uriMap: uriMap,
    manifest: manifest,
  );
  final CoverageResult rendered = _renderCoverageFiles(
    resolved.files,
    resolved.urisByPath,
    checkIgnoredLines: checkIgnoredLines,
    resolveSource: resolveSource,
    ignores: ignores,
    ignoredLinesCache: ignoredCache,
  );
  if (rendered.hadRecords) return rendered;
  final _LoadedScope loaded = await _loadedScope(
    rpc,
    isolates,
    libraries,
    paths: paths,
    manifest: manifest,
  );
  return (
    lcov: rendered.lcov,
    hadRecords: false,
    hadMatchingLibrary: loaded.hadLibrary,
    hadFunctions: loaded.hadFunctions,
  );
}

/// Whether a library in coverage scope was loaded, and whether one has a
/// function that the VM counts.
typedef _LoadedScope = ({bool hadLibrary, bool hadFunctions});

/// Also what counts when the VM does not say, so that a collection that failed
/// never passes for a test with nothing to cover.
const _LoadedScope _loadedFunctions = (hadLibrary: true, hadFunctions: true);

Future<_LoadedScope> _loadedScope(
  _VmServiceRpc rpc,
  List<dynamic> isolates,
  List<String> libraries, {
  required ExecPaths? paths,
  required Set<String>? manifest,
}) async {
  if (isolates.isEmpty) return _loadedFunctions;
  bool inScope(String uri) => _matchesCoverageTarget(
    uri,
    libraries,
    paths: paths,
    manifest: manifest,
  );
  var hadLibrary = false;
  for (final iso in isolates) {
    final id = (iso as Map)['id'] as String;
    final Map<String, dynamic> isolate = await rpc.call('getIsolate', {
      'isolateId': id,
    });
    final Object? loaded = isolate['libraries'];
    if (loaded is! List) return _loadedFunctions;
    for (final Map<dynamic, dynamic> entry
        in loaded.cast<Map<dynamic, dynamic>>()) {
      if (!inScope(entry['uri'] as String)) continue;
      hadLibrary = true;
      if (await _hasCountedFunction(rpc, id, entry['id'], inScope: inScope)) {
        return _loadedFunctions;
      }
    }
  }
  return (hadLibrary: hadLibrary, hadFunctions: false);
}

/// Whether library [libraryId] has a function that the VM reports lines for,
/// in a script that is [inScope]. True when the VM does not say.
Future<bool> _hasCountedFunction(
  _VmServiceRpc rpc,
  String isolateId,
  Object? libraryId, {
  required bool Function(String uri) inScope,
}) async {
  Future<Map<String, dynamic>> getObject(String id) =>
      rpc.call('getObject', {'isolateId': isolateId, 'objectId': id});

  if (libraryId is! String) return true;
  final Map<String, dynamic> library = await getObject(libraryId);
  final Object? functions = library['functions'];
  final Object? classes = library['classes'];
  if (!_isVmType(library, 'Library') ||
      functions is! List ||
      classes is! List) {
    return true;
  }
  if (functions.any((f) => _isCounted(_asMap(f), inScope: inScope))) {
    return true;
  }
  for (final Object? ref in classes) {
    final Object? classId = _asMap(ref)?['id'];
    if (classId is! String) return true;
    final Map<String, dynamic> cls = await getObject(classId);
    final Object? members = cls['functions'];
    if (!_isVmType(cls, 'Class') || members is! List) return true;
    if (members.any((f) => _isCounted(_asMap(f), cls: cls, inScope: inScope))) {
      return true;
    }
  }
  return false;
}

/// Whether the VM reports lines for [function], a member of [cls] or of a
/// library: the rules of `SourceReport::ShouldSkipFunction` in the Dart VM, as
/// far as the VM service shows them.
bool _isCounted(
  Map<String, dynamic>? function, {
  required bool Function(String uri) inScope,
  Map<String, dynamic>? cls,
}) {
  if (function == null) return true;
  // The getter of a static constant is implicit.
  if (function['implicit'] == true || function['abstract'] == true) {
    return false;
  }
  final Map<String, dynamic>? location = _asMap(function['location']);
  final Object? start = location?['tokenPos'];
  if (location == null || start is! int) return true;
  // What the compiler adds has no text of its own: a default constructor, or a
  // member that forwards to `noSuchMethod`.
  if (start < 0 || start == location['endTokenPos']) return false;
  if (cls != null && _isEnumConstructor(function, cls)) return false;
  final Object? uri = _asMap(location['script'])?['uri'];
  return uri is! String || inScope(uri);
}

/// Whether [function] is a constructor of the enum [cls] that is no factory:
/// it only runs for constants.
bool _isEnumConstructor(
  Map<String, dynamic> function,
  Map<String, dynamic> cls,
) {
  if (_asMap(cls['super'])?['name'] != '_Enum') return false;
  final Object? name = function['name'];
  return function['static'] != true &&
      name is String &&
      (name == cls['name'] || name.startsWith('${cls['name']}.'));
}

/// Decides whether loaded library [uri] is in coverage scope.
///
/// With [paths] (a `uriMap`), ignores [libraries] and checks the map and
/// [manifest], including `org-dartlang-app:` and `file:` forms of mapped or
/// manifest paths. Without [paths], keeps the [libraries] prefix filter.
bool _matchesCoverageTarget(
  String uri,
  List<String> libraries, {
  required ExecPaths? paths,
  required Set<String>? manifest,
}) {
  if (paths == null) {
    if (libraries.isNotEmpty && !libraries.any(uri.startsWith)) {
      return false;
    }
    return _isCollectibleUri(uri, paths: null, manifest: manifest);
  }
  if (_isCollectibleUri(uri, paths: paths, manifest: manifest)) return true;
  final Uri? parsed = Uri.tryParse(uri);
  if (parsed == null ||
      (parsed.scheme != 'org-dartlang-app' && parsed.scheme != 'file')) {
    return false;
  }
  if (paths.resolve(uri) != null) return false;
  final List<String> segments = parsed.pathSegments;
  if (segments.isEmpty) return false;
  if (parsed.scheme == 'org-dartlang-app') {
    final String? appResolved = paths.resolve(
      Uri(scheme: 'file', host: '', pathSegments: segments).toString(),
    );
    if (appResolved != null) {
      return manifest == null || manifest.contains(appResolved);
    }
  }
  if (manifest == null) return false;
  final filePath = '/${segments.join('/')}';
  return manifest.any(
    (String entry) =>
        entry.isNotEmpty &&
        (filePath == '/$entry' || filePath.endsWith('/$entry')),
  );
}

bool _isCollectibleUri(
  String uri, {
  required ExecPaths? paths,
  required Set<String>? manifest,
}) {
  if (uri.isEmpty) return false;
  final Uri? parsed = Uri.tryParse(uri);
  if (parsed == null ||
      parsed.scheme == 'evaluate' ||
      parsed.scheme == 'dart') {
    return false;
  }
  if (paths == null) return true;
  final String? resolved = paths.resolve(uri);
  if (resolved == null) return false;
  return manifest == null || manifest.contains(resolved);
}

Map<String, LcovFile> _collectReportFiles(
  Map<String, dynamic> report, {
  required bool functionCoverage,
  required bool readBranchCoverage,
  required bool initializeBranchCoverage,
}) {
  final List<dynamic> scripts = (report['scripts'] as List?) ?? const [];
  final List<dynamic> ranges = (report['ranges'] as List?) ?? const [];
  final scriptUris = <int, String>{};
  for (var i = 0; i < scripts.length; i++) {
    final Map<String, dynamic> s = (scripts[i] as Map).cast<String, dynamic>();
    scriptUris[i] = s['uri'] as String;
  }
  final files = <String, LcovFile>{};
  for (final range in ranges) {
    final Map<String, dynamic> r = (range as Map).cast<String, dynamic>();
    final scriptIndex = r['scriptIndex'] as int?;
    if (scriptIndex == null) continue;
    final String? uri = scriptUris[scriptIndex];
    if (uri == null || uri.startsWith('dart:')) continue;
    final Map<String, dynamic>? coverage = (r['coverage'] as Map?)
        ?.cast<String, dynamic>();
    if (coverage == null) continue;
    final LcovFile file = files.putIfAbsent(
      uri,
      () => LcovFile(
        funcNames: functionCoverage ? <int, String>{} : null,
        funcHits: functionCoverage ? <int, int>{} : null,
        branchHits: initializeBranchCoverage ? <int, int>{} : null,
      ),
    );
    for (final int line
        in (coverage['hits'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      file.lineHits[line] = (file.lineHits[line] ?? 0) + 1;
    }
    for (final int line
        in (coverage['misses'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      file.lineHits.putIfAbsent(line, () => 0);
    }
    if (!readBranchCoverage) continue;
    final Map<String, dynamic>? branches = (r['branchCoverage'] as Map?)
        ?.cast<String, dynamic>();
    if (branches == null) continue;
    final Map<int, int> branchHits = file.branchHits ??= <int, int>{};
    for (final int line
        in (branches['hits'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      branchHits[line] = (branchHits[line] ?? 0) + 1;
    }
    for (final int line
        in (branches['misses'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      branchHits.putIfAbsent(line, () => 0);
    }
  }
  return files;
}

Future<void> _addFunctionsForReport(
  _VmServiceRpc rpc,
  String isolateId,
  Map<String, dynamic> report,
  Map<String, LcovFile> files, {
  required bool Function(String uri) isCollectible,
}) async {
  final List<dynamic> scripts = (report['scripts'] as List?) ?? const [];
  final List<dynamic> ranges = (report['ranges'] as List?) ?? const [];
  final targetScripts = <String, Map<String, dynamic>>{};
  for (final range in ranges) {
    final Map<String, dynamic> r = (range as Map).cast<String, dynamic>();
    final index = r['scriptIndex'] as int?;
    if (index == null || index < 0 || index >= scripts.length) continue;
    final Map<String, dynamic> ref = (scripts[index] as Map)
        .cast<String, dynamic>();
    final Object? id = ref['id'];
    final uri = ref['uri'] as String?;
    if (id is String && uri != null && isCollectible(uri)) {
      targetScripts.putIfAbsent(id, () => ref);
    }
  }
  if (targetScripts.isEmpty) return;

  final objectCache = <String, Future<Map<String, dynamic>>>{};
  Future<Map<String, dynamic>> getObject(String id) => objectCache.putIfAbsent(
    id,
    () => rpc.call('getObject', {'isolateId': isolateId, 'objectId': id}),
  );
  final scriptsById = <String, Map<String, dynamic>>{};
  await Future.wait(
    targetScripts.keys.map((String id) async {
      final Map<String, dynamic> obj = await getObject(id);
      if (_isVmType(obj, 'Script')) scriptsById[id] = obj;
    }),
  );
  Future<Map<String, dynamic>?> scriptObject(String id) async {
    final Map<String, dynamic>? existing = scriptsById[id];
    if (existing != null) return existing;
    final Map<String, dynamic> obj = await getObject(id);
    if (!_isVmType(obj, 'Script')) return null;
    scriptsById[id] = obj;
    return obj;
  }

  final libRefs = <String, Map<String, dynamic>>{};
  for (final Map<String, dynamic> script in scriptsById.values) {
    final Object? lib = script['library'];
    if (lib is! Map) continue;
    final Map<String, dynamic> ref = lib.cast<String, dynamic>();
    final Object? id = ref['id'];
    if (id is String) libRefs.putIfAbsent(id, () => ref);
  }
  final librariesById = <String, Map<String, dynamic>>{};
  await Future.wait(
    libRefs.keys.map((String id) async {
      final Map<String, dynamic> obj = await getObject(id);
      if (_isVmType(obj, 'Library')) librariesById[id] = obj;
    }),
  );
  if (librariesById.isEmpty) return;

  final classesById = <String, Map<String, dynamic>>{};
  final classNamesById = <String, String>{};
  Future<void> loadClass(String id) async {
    final Map<String, dynamic> obj = await getObject(id);
    if (!_isVmType(obj, 'Class')) return;
    classesById[id] = obj;
    final Object? name = obj['name'];
    if (name is String) classNamesById[id] = name;
  }

  final classIds = <String>{};
  for (final Map<String, dynamic> lib in librariesById.values) {
    final Object? classes = lib['classes'];
    if (classes is! List) continue;
    for (final Object? cls in classes) {
      if (cls is! Map) continue;
      final Object? id = cls['id'];
      if (id is String) classIds.add(id);
    }
  }
  await Future.wait(classIds.map(loadClass));

  Future<Map<String, dynamic>?> classObject(String id) async {
    final Map<String, dynamic>? existing = classesById[id];
    if (existing != null) return existing;
    await loadClass(id);
    return classesById[id];
  }

  Future<void> processFunction(Map<String, dynamic> ref) async {
    if (ref['implicit'] == true || ref['abstract'] == true) return;
    var func = ref;
    Map<String, dynamic>? location = _asMap(func['location']);
    if (location == null) {
      final Object? id = func['id'];
      if (id is! String) return;
      final Map<String, dynamic> obj = await getObject(id);
      if (!_isVmType(obj, 'Function')) return;
      if (obj['implicit'] == true || obj['abstract'] == true) return;
      func = obj;
      location = _asMap(obj['location']);
    }
    if (location == null) return;
    final Map<String, dynamic>? locScript = _asMap(location['script']);
    if (locScript == null) return;
    var locUri = locScript['uri'] as String?;
    final Object? lineValue = location['line'];
    int? line = lineValue is int ? lineValue : null;
    final Object? tokenValue = location['tokenPos'];
    final int? tokenPos = tokenValue is int ? tokenValue : null;
    if (line == null && (tokenPos == null || tokenPos < 0)) return;
    if (locUri == null || locUri.isEmpty || line == null) {
      final Object? scriptId = locScript['id'];
      if (scriptId is! String) return;
      final Map<String, dynamic>? script = await scriptObject(scriptId);
      if (script == null) return;
      if (locUri == null || locUri.isEmpty) {
        final Object? uriValue = script['uri'];
        if (uriValue is String) locUri = uriValue;
      }
      if (line == null && tokenPos != null && tokenPos >= 0) {
        line = _lineFromTokenPos(script, tokenPos);
      }
    }
    if (locUri == null || locUri.isEmpty || line == null) return;
    if (!isCollectible(locUri)) return;
    var name = func['name'] as String?;
    name ??= 'Function:${location['tokenPos']}';
    final Map<String, dynamic>? owner = _asMap(func['owner']);
    if (owner != null) {
      final Object? ownerType = owner['type'];
      if (ownerType == 'Class' || ownerType == '@Class') {
        var ownerName = owner['name'] as String?;
        final Object? ownerIdValue = owner['id'];
        final String? ownerId = ownerIdValue is String ? ownerIdValue : null;
        if ((ownerName == null || ownerName.isEmpty) && ownerId != null) {
          final String? cached = classNamesById[ownerId];
          if (cached != null) {
            ownerName = cached;
          } else {
            final Map<String, dynamic>? cls = await classObject(ownerId);
            final Object? clsName = cls?['name'];
            if (clsName is String) {
              ownerName = clsName;
              classNamesById[ownerId] = clsName;
            }
          }
        }
        if (ownerName != null) name = '$ownerName.$name';
      }
    }
    final LcovFile file = files.putIfAbsent(
      locUri,
      () => LcovFile(funcNames: <int, String>{}, funcHits: <int, int>{}),
    );
    file.funcNames ??= <int, String>{};
    file.funcHits ??= <int, int>{};
    file.funcNames![line] = name;
  }

  final processedLibs = <String>{};
  final tasks = <Future<void>>[];
  void schedule(List<dynamic>? functions) {
    if (functions == null) return;
    for (final Object? func in functions) {
      final Map<String, dynamic>? map = _asMap(func);
      if (map != null) tasks.add(processFunction(map));
    }
  }

  for (final MapEntry<String, Map<String, dynamic>> entry
      in librariesById.entries) {
    if (!processedLibs.add(entry.key)) continue;
    final Map<String, dynamic> lib = entry.value;
    schedule(lib['functions'] as List?);
    final Object? classes = lib['classes'];
    if (classes is! List) continue;
    for (final Object? clsRef in classes) {
      if (clsRef is! Map) continue;
      final Object? id = clsRef['id'];
      if (id is String) schedule(classesById[id]?['functions'] as List?);
    }
  }
  await Future.wait(tasks);
}

Map<String, dynamic>? _asMap(Object? value) =>
    value is Map ? value.cast<String, dynamic>() : null;

bool _isVmType(Map<String, dynamic> obj, String name) {
  final Object? type = obj['type'];
  return type == name || type == '@$name';
}

int? _lineFromTokenPos(Map<String, dynamic> script, int tokenPos) {
  final Object? table = script['tokenPosTable'];
  if (table is! List) return null;
  var min = 0;
  int max = table.length;
  while (min < max) {
    final int mid = min + ((max - min) >> 1);
    final Object? row = table[mid];
    if (row is! List || row.length < 2 || row[1] is! int) return null;
    if ((row[1] as int) > tokenPos) {
      max = mid;
    } else {
      for (var i = 1; i + 1 < row.length; i += 2) {
        if (row[i] == tokenPos) {
          final Object? line = row[0];
          return line is int ? line : null;
        }
      }
      min = mid + 1;
    }
  }
  return null;
}

void _mergeFiles(Map<String, LcovFile> into, Map<String, LcovFile> from) {
  for (final MapEntry<String, LcovFile> entry in from.entries) {
    final LcovFile src = entry.value;
    final LcovFile target = into.putIfAbsent(
      entry.key,
      () => LcovFile(
        funcNames: src.funcNames == null ? null : <int, String>{},
        funcHits: src.funcHits == null ? null : <int, int>{},
        branchHits: src.branchHits == null ? null : <int, int>{},
      ),
    );
    for (final MapEntry<int, int> e in src.lineHits.entries) {
      target.lineHits[e.key] = (target.lineHits[e.key] ?? 0) + e.value;
    }
    if (src.funcNames != null) {
      final Map<int, String> names = target.funcNames ??= <int, String>{};
      names.addAll(src.funcNames!);
    }
    if (src.branchHits != null) {
      final Map<int, int> branches = target.branchHits ??= <int, int>{};
      for (final MapEntry<int, int> e in src.branchHits!.entries) {
        branches[e.key] = (branches[e.key] ?? 0) + e.value;
      }
    }
  }
}

({Map<String, LcovFile> files, Map<String, Set<String>> urisByPath})
_resolveAndMergeFiles(
  Map<String, LcovFile> raw, {
  Map<String, String>? uriMap,
  Set<String>? manifest,
}) {
  final ExecPaths? paths = uriMap == null ? null : ExecPaths(uriMap);
  final files = <String, LcovFile>{};
  final urisByPath = <String, Set<String>>{};
  for (final MapEntry<String, LcovFile> entry in raw.entries) {
    final String rawUri = entry.key;
    final String path;
    if (paths != null) {
      final String? resolved = paths.resolve(rawUri);
      if (resolved == null) continue;
      if (manifest != null && !manifest.contains(resolved)) continue;
      path = resolved;
    } else {
      path = rawUri.startsWith('file://')
          ? Uri.parse(rawUri).toFilePath()
          : rawUri;
    }
    urisByPath.putIfAbsent(path, () => <String>{}).add(rawUri);
    final LcovFile src = entry.value;
    final LcovFile target = files.putIfAbsent(
      path,
      () => LcovFile(
        funcNames: src.funcNames == null ? null : <int, String>{},
        funcHits: src.funcHits == null ? null : <int, int>{},
        branchHits: src.branchHits == null ? null : <int, int>{},
      ),
    );
    for (final MapEntry<int, int> e in src.lineHits.entries) {
      target.lineHits[e.key] = (target.lineHits[e.key] ?? 0) + e.value;
    }
    if (src.funcNames != null) {
      final Map<int, String> names = target.funcNames ??= <int, String>{};
      names.addAll(src.funcNames!);
    }
    if (src.branchHits != null) {
      final Map<int, int> branches = target.branchHits ??= <int, int>{};
      for (final MapEntry<int, int> e in src.branchHits!.entries) {
        branches[e.key] = (branches[e.key] ?? 0) + e.value;
      }
    }
  }
  return (files: files, urisByPath: urisByPath);
}

CoverageResult _renderCoverageFiles(
  Map<String, LcovFile> files,
  Map<String, Set<String>> urisByPath, {
  required bool checkIgnoredLines,
  required SourceFileResolver? resolveSource,
  required IgnoreComments? ignores,
  Map<String, List<IgnoredLineRange>?>? ignoredLinesCache,
}) {
  final Map<String, List<IgnoredLineRange>?> cache =
      ignoredLinesCache ?? <String, List<IgnoredLineRange>?>{};
  final rendered = <String, LcovFile>{};
  var hadRecords = false;
  for (final String path in files.keys.toList()..sort()) {
    LcovFile file = files[path]!;
    if (file.lineHits.isEmpty) continue;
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
          ignores,
        );
        cache[path] = ignored;
      }
      if (ignored == null) continue;
      if (ignored.isNotEmpty) file = _filterIgnoredFile(file, ignored);
    }
    if (file.lineHits.isEmpty) continue;
    final Map<int, String>? names = file.funcNames;
    rendered[path] = LcovFile(
      lineHits: file.lineHits,
      funcNames: names,
      funcHits: names == null
          ? null
          : {
              for (final line in names.keys) line: file.lineHits[line] ?? 0,
            },
      branchHits: file.branchHits,
    );
  }
  final String lcov = rendered.isEmpty
      ? ''
      : formatLcov(rendered, includeBranchSummary: true).trimRight();
  return (
    lcov: lcov,
    hadRecords: hadRecords,
    hadMatchingLibrary: true,
    hadFunctions: true,
  );
}

LcovFile _filterIgnoredFile(LcovFile file, List<IgnoredLineRange> ignored) {
  final Map<int, String>? names = file.funcNames;
  final Map<int, int>? branches = file.branchHits;
  return LcovFile(
    lineHits: {
      for (final e in file.lineHits.entries)
        if (!isLineIgnored(ignored, e.key)) e.key: e.value,
    },
    funcNames: names == null
        ? null
        : {
            for (final e in names.entries)
              if (!isLineIgnored(ignored, e.key)) e.key: e.value,
          },
    branchHits: branches == null
        ? null
        : {
            for (final e in branches.entries)
              if (!isLineIgnored(ignored, e.key)) e.key: e.value,
          },
  );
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
          'params': ?params,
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
  IgnoreComments? ignores,
  Map<String, List<IgnoredLineRange>?>? ignoredLinesCache,
  Map<String, String>? uriMap,
  Set<String>? manifest,
}) {
  if (uriMap != null && hasEmptyCoverageScope(uriMap, manifest)) {
    return (
      lcov: '',
      hadRecords: true,
      hadMatchingLibrary: false,
      hadFunctions: false,
    );
  }
  final Map<String, LcovFile> rawFiles = _collectReportFiles(
    report,
    functionCoverage: false,
    readBranchCoverage: true,
    initializeBranchCoverage: false,
  );
  final ({Map<String, LcovFile> files, Map<String, Set<String>> urisByPath})
  resolved = _resolveAndMergeFiles(
    rawFiles,
    uriMap: uriMap,
    manifest: manifest,
  );
  return _renderCoverageFiles(
    resolved.files,
    resolved.urisByPath,
    checkIgnoredLines: checkIgnoredLines,
    resolveSource: resolveSource,
    ignores: ignores,
    ignoredLinesCache: ignoredLinesCache,
  );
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

List<IgnoredLineRange>? _ignoredLinesForPath(
  String exec,
  Set<String> uris,
  SourceFileResolver? resolveSource,
  IgnoreComments? ignores,
) {
  final ({String shownPath, Map<int, String>? lines})? found = ignores?.call(
    exec,
  );
  final Map<int, String>? lines = found?.lines;
  if (found == null || lines == null) {
    if (found != null && resolveSource?.call(exec) == null) {
      throw FormatException(
        'the test ran $exec from a program that the build does not know, so '
        'its coverage:ignore comments are missing; add the file to the data of '
        'the test',
      );
    }
    return _readIgnoredLines(
      _resolveReadableExecPath(exec, uris, resolveSource),
    );
  }
  final int last = lines.keys.reduce((a, b) => a > b ? a : b);
  return parseIgnoredLines(found.shownPath, [
    for (var line = 1; line <= last; line++) lines[line] ?? '',
  ]);
}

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

/// Reads the JSON coverage map written by `write_coverage_files`.
///
/// Throws [FormatException] when the file cannot be read or is not a JSON
/// string-to-string object.
Map<String, String> readUriMap(String path) =>
    _readStringMap('$_mapName $path', _readJson(path, _mapName));

const String _mapName = 'RULES_DART_COVERAGE_MAP';
const String _ignoresName = 'RULES_DART_COVERAGE_IGNORES';

/// Reads the `// coverage:ignore-*` lines written by `write_coverage_files`: a
/// JSON object of exec path to line number to line, or to null for a source the
/// build did not read. [shownPath] is how a message names the file of an exec
/// path.
///
/// Throws [FormatException] as [readUriMap] does.
IgnoreComments readIgnoreComments(
  String path,
  String Function(String execPath) shownPath,
) {
  final name = '$_ignoresName $path';
  final byPath = <String, Map<int, String>?>{
    for (final MapEntry<String, dynamic> file in _readObject(
      name,
      _readJson(path, _ignoresName),
    ).entries)
      file.key: file.value == null
          ? null
          : {
              for (final MapEntry<String, String> line in _readStringMap(
                name,
                file.value,
              ).entries)
                int.parse(line.key): line.value,
            },
  };
  return (String execPath) => byPath.containsKey(execPath)
      ? (shownPath: shownPath(execPath), lines: byPath[execPath])
      : null;
}

Object? _readJson(String path, String name) {
  try {
    return json.decode(File(path).readAsStringSync());
  } on FileSystemException catch (e) {
    throw FormatException('cannot read $name $path: ${e.message}');
  } on FormatException catch (e) {
    throw FormatException('$name $path is not JSON: ${e.message}');
  }
}

Map<String, dynamic> _readObject(String name, Object? decoded) =>
    decoded is Map<String, dynamic>
    ? decoded
    : throw FormatException('$name is not a JSON object');

Map<String, String> _readStringMap(String name, Object? decoded) => {
  for (final MapEntry<String, dynamic> entry in _readObject(
    name,
    decoded,
  ).entries)
    entry.key: entry.value is String
        ? entry.value as String
        : throw FormatException('$name has non-string value for ${entry.key}'),
};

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
