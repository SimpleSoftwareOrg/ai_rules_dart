// @dart=3.11
import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:coverage/coverage.dart';
import 'package:vm_service/vm_service.dart';

import 'test_runner_coverage.dart';

/// How long to keep retrying the connection to the VM service.
const _connectTimeout = Duration(seconds: 30);

/// How long collection may take to finish once the VM has exited.
const _finishTimeout = Duration(seconds: 60);

/// Everything collected from the VM, or what went wrong collecting it.
typedef _Collected = ({
  Map<String, HitMap>? hitMaps,
  int isolatesCollected,
  bool nothingToCount,
  List<String> problems,
  CoverageInputs? inputs,
});

/// Outcome of [collectCoverageFromService]: merged hit maps keyed by script
/// URI, any isolate errors, the number of isolate groups collected, and whether
/// there are no hits because no loaded library in scope has a function that the
/// VM counts.
typedef ServiceCoverage = ({
  Map<String, HitMap> hitMaps,
  List<String> problems,
  int isolatesCollected,
  bool nothingToCount,
});

/// The collection of one VM run, started when the VM is.
class CoverageSession {
  CoverageSession._(this._config, this._collected);

  /// Starts collecting from [vm], which must have been started with
  /// [CoverageConfig.vmFlags].
  ///
  /// When [runnerIsRoot] is true (`package:test`'s runner is the VM's root
  /// isolate named `'main'`), the runner's isolate group is excluded from
  /// coverage collection so only the spawned suite group(s) are collected.
  factory CoverageSession.attach(
    CoverageConfig config,
    Process vm, {
    bool runnerIsRoot = false,
  }) {
    return CoverageSession._(
      config,
      _collect(config, vm, runnerIsRoot: runnerIsRoot),
    );
  }

  final CoverageConfig _config;
  final Future<_Collected> _collected;

  /// Writes the LCOV once the VM has exited with [vmCode], and returns the
  /// process exit code: [vmCode] when coverage worked, otherwise non-zero with
  /// a message on stderr naming what failed.
  Future<int> finish(int vmCode) async {
    try {
      return await _finish(vmCode);
    } finally {
      removeServiceInfo(_config.serviceInfoPath);
    }
  }

  Future<int> _finish(int vmCode) async {
    try {
      final _Collected collected = await _collected.timeout(
        _finishTimeout,
        onTimeout: () => (
          hitMaps: null,
          isolatesCollected: 0,
          nothingToCount: false,
          problems: ['collection did not finish after the VM exited'],
          inputs: null,
        ),
      );
      return _write(vmCode, collected);
    } on CoverageFailure catch (e) {
      return _failed(vmCode, e.message);
    }
  }

  int _write(int vmCode, _Collected collected) {
    final Map<String, HitMap>? hitMaps = collected.hitMaps;
    final CoverageInputs? inputs = collected.inputs;
    if (hitMaps == null || inputs == null) {
      return _failed(vmCode, collected.problems.join('; '));
    }
    final LcovResult result = lcovFromHitMaps(
      hits: hitMaps,
      uriMap: inputs.uriMap,
      manifest: inputs.manifest,
      partial: collected.problems,
      scoped: collectionScope(inputs).isNotEmpty,
      isolatesCollected: collected.isolatesCollected,
      nothingToCount: collected.nothingToCount,
      resolveSource: _config.resolveSource,
      ignores: _config.ignores,
    );
    final String? error = result.error;
    if (error != null) return _failed(vmCode, error);
    File(_config.output).writeAsStringSync(result.lcov);
    if (collected.nothingToCount) stderr.writeln(nothingToCountMessage);
    return vmCode;
  }

  int _failed(int vmCode, String message) {
    stderr.writeln('dart_test: coverage failed: $message');
    return vmCode == 0 ? 1 : vmCode;
  }
}

/// Collects from [vm]; if that fails, kills it, since a VM paused at exit
/// would otherwise wait for a collector that is gone until Bazel's timeout.
Future<_Collected> _collect(
  CoverageConfig config,
  Process vm, {
  required bool runnerIsRoot,
}) async {
  final _Collected collected = await _collectFrom(
    config,
    vm.exitCode,
    runnerIsRoot: runnerIsRoot,
  );
  if (collected.hitMaps == null) vm.kill();
  return collected;
}

Future<_Collected> _collectFrom(
  CoverageConfig config,
  Future<int> exited, {
  required bool runnerIsRoot,
}) async {
  try {
    final CoverageInputs inputs = readCoverageInputs(config);
    final Set<String> scope = collectionScope(inputs);
    final paths = ExecPaths(inputs.uriMap);
    final Uri uri = await awaitServiceUri(File(config.serviceInfoPath), exited);
    final VmService service = await _connectVmService(uri, _connectTimeout);
    try {
      final ServiceCoverage collected = await collectCoverageFromService(
        service,
        scopedPackages: scope,
        includeScript: (String scriptUri) {
          final String? resolved = paths.resolve(scriptUri);
          if (resolved == null) return false;
          final Set<String>? manifest = inputs.manifest;
          return manifest == null || manifest.contains(resolved);
        },
        runnerIsRoot: runnerIsRoot,
      );
      return (
        hitMaps: collected.hitMaps,
        isolatesCollected: collected.isolatesCollected,
        nothingToCount: collected.nothingToCount,
        problems: collected.problems,
        inputs: inputs,
      );
    } finally {
      await service.dispose();
    }
  } on CoverageFailure catch (e) {
    return (
      hitMaps: null,
      isolatesCollected: 0,
      nothingToCount: false,
      problems: [e.message],
      inputs: null,
    );
  } on Exception catch (e) {
    return (
      hitMaps: null,
      isolatesCollected: 0,
      nothingToCount: false,
      problems: ['cannot collect from the VM service: $e'],
      inputs: null,
    );
  }
}

/// Collects line, function, and branch coverage from a connected [service].
///
/// Listens for every isolate to reach `PauseExit`, collects once per isolate
/// group from its last exiting isolate, and resumes isolates afterwards.
Future<ServiceCoverage> collectCoverageFromService(
  VmService service, {
  Set<String> scopedPackages = const <String>{},
  bool Function(String scriptUri)? includeScript,
  bool runnerIsRoot = false,
}) async {
  final hitMaps = <String, HitMap>{};
  final problems = <String>[];
  var isolatesCollected = 0;
  var hadLibrary = false;
  var hadFunctions = false;

  await _waitForIsolatesAndCollect(service, problems, (String isolateId) async {
    final _GroupCoverage? group = await _collectIsolateGroup(
      service,
      isolateId,
      scopedPackages: scopedPackages,
      includeScript: includeScript,
      problems: problems,
    );
    if (group != null) {
      isolatesCollected++;
      hitMaps.merge(group.hitMaps);
      hadLibrary |= group.loaded.hadLibrary;
      hadFunctions |= group.loaded.hadFunctions;
    }
  }, runnerIsRoot: runnerIsRoot);

  return (
    hitMaps: hitMaps,
    problems: problems,
    isolatesCollected: isolatesCollected,
    nothingToCount: hadLibrary && !hadFunctions,
  );
}

/// Whether a library in coverage scope was loaded, and whether one has a
/// function that the VM counts.
typedef _LoadedScope = ({bool hadLibrary, bool hadFunctions});

/// What one isolate group reported.
typedef _GroupCoverage = ({Map<String, HitMap> hitMaps, _LoadedScope loaded});

/// Asks the VM what the libraries of [isolateId] in scope have to count, for a
/// report without a line: a library of constants has none, and a collection that
/// lost its lines has functions all the same.
Future<_LoadedScope> _loadedScope(
  VmService service,
  String isolateId, {
  required bool Function(String? scriptUri) inScope,
}) async {
  final Isolate isolate = await service.getIsolate(isolateId);
  var hadLibrary = false;
  for (final LibraryRef library in isolate.libraries ?? const <LibraryRef>[]) {
    if (!inScope(library.uri)) continue;
    hadLibrary = true;
    if (await _hasCountedFunction(service, isolateId, library, inScope)) {
      return (hadLibrary: true, hadFunctions: true);
    }
  }
  return (hadLibrary: hadLibrary, hadFunctions: false);
}

/// Whether [ref] has a function that the VM reports lines for, in a script that
/// is [inScope]. True when the VM does not say.
Future<bool> _hasCountedFunction(
  VmService service,
  String isolateId,
  LibraryRef ref,
  bool Function(String? scriptUri) inScope,
) async {
  final Obj library = await service.getObject(isolateId, ref.id!);
  if (library is! Library) return true;
  final List<FuncRef>? functions = library.functions;
  final List<ClassRef>? classes = library.classes;
  if (functions == null || classes == null) return true;
  if (functions.any((f) => _isCounted(f, null, inScope))) return true;
  for (final ClassRef classRef in classes) {
    final Obj cls = await service.getObject(isolateId, classRef.id!);
    if (cls is! Class) return true;
    final List<FuncRef>? members = cls.functions;
    if (members == null) return true;
    if (members.any((f) => _isCounted(f, cls, inScope))) return true;
  }
  return false;
}

/// Whether the VM reports lines for [function], a member of [cls] or of a
/// library: the rules of `SourceReport::ShouldSkipFunction` in the Dart VM, as
/// far as the VM service shows them.
bool _isCounted(
  FuncRef function,
  Class? cls,
  bool Function(String? scriptUri) inScope,
) {
  // The getter of a static constant is implicit.
  if ((function.implicit ?? false) || (function.isAbstract ?? false)) {
    return false;
  }
  final SourceLocation? location = function.location;
  final int? start = location?.tokenPos;
  if (location == null || start == null) return true;
  // What the compiler adds has no text of its own: a default constructor, or a
  // member that forwards to `noSuchMethod`.
  if (start < 0 || start == location.endTokenPos) return false;
  if (cls != null && _isEnumConstructor(function, cls)) return false;
  final String? uri = location.script?.uri;
  return uri == null || inScope(uri);
}

/// Whether [function] is a constructor of the enum [cls] that is no factory:
/// it only runs for constants.
bool _isEnumConstructor(FuncRef function, Class cls) {
  final String? name = function.name;
  return cls.superClass?.name == '_Enum' &&
      !(function.isStatic ?? false) &&
      name != null &&
      (name == cls.name || name.startsWith('${cls.name}.'));
}

Future<VmService> _connectVmService(Uri serviceUri, Duration timeout) async {
  final List<String> segments = [
    for (final segment in serviceUri.pathSegments)
      if (segment.isNotEmpty) segment,
    'ws',
  ];
  final Uri wsUri = serviceUri.replace(
    scheme: serviceUri.scheme == 'https' ? 'wss' : 'ws',
    pathSegments: segments,
  );
  final watch = Stopwatch()..start();
  const retryInterval = Duration(milliseconds: 200);
  while (true) {
    WebSocket? socket;
    VmService? service;
    try {
      socket = await WebSocket.connect(
        '$wsUri',
        compression: CompressionOptions.compressionOff,
      );
      service = VmService(socket, socket.add, disposeHandler: socket.close);
      await service.getVM().timeout(retryInterval);
      return service;
    } on Exception catch (e) {
      if (service != null) {
        await service.dispose();
      } else if (socket != null) {
        await socket.close();
      }
      if (watch.elapsed >= timeout) {
        throw CoverageFailure(
          'cannot connect to VM service at $wsUri within $timeout: $e',
        );
      }
      await Future<void>.delayed(retryInterval);
    }
  }
}

/// Memoizes and pipelines `getObject` calls for one isolate's coverage pass.
///
/// Prefetches target `Script`s immediately, and as each `Script` or `Library`
/// response arrives, immediately prefetches its `Library` or `Class`es without
/// waiting for sibling responses. Speculative prefetch futures always have an
/// error listener attached so un-awaited failures never raise unhandled async
/// exceptions if collection aborts early, while still propagating when awaited.
class _IsolateObjectCache {
  _IsolateObjectCache(this._service, this._isolateId);

  final VmService _service;
  final String _isolateId;
  final Map<String, Future<Obj>> _objects = <String, Future<Obj>>{};

  /// Returns the cached or in-flight `getObject` future for [objectId].
  Future<Obj> getObject(String objectId, {bool prefetchChildren = false}) {
    final Future<Obj>? existing = _objects[objectId];
    if (existing != null) return existing;
    final future = Future<Obj>.sync(
      () => _service.getObject(_isolateId, objectId),
    );
    _objects[objectId] = future;
    // Ignore both errors on [future] and any errors thrown inside the
    // continuation (e.g., if the service is disposed before it runs), while
    // keeping any error on [future] itself when awaited.
    future.then<void>((Obj object) {
      if (!prefetchChildren) return;
      switch (object) {
        case Script(:final library):
          prefetch(library?.id);
        case Library(:final classes):
          for (final ClassRef cls in classes ?? const <ClassRef>[]) {
            prefetch(cls.id);
          }
      }
    }).ignore();
    return future;
  }

  /// Awaits all [ids] via [getObject] and returns those that are [T], keyed by id.
  Future<Map<String, T>> getTypedObjects<T extends Obj>(
    Iterable<String> ids,
  ) async {
    if (ids.isEmpty) return <String, T>{};
    final List<Obj> objects = await Future.wait([
      for (final id in ids) getObject(id),
    ]);
    final result = <String, T>{};
    for (final obj in objects) {
      final String? id = obj.id;
      if (obj is T && id != null) result[id] = obj;
    }
    return result;
  }

  /// Starts fetching [objectId] and its downstream coverage objects if
  /// non-empty and not already cached or in flight.
  void prefetch(String? objectId) {
    if (objectId == null ||
        objectId.isEmpty ||
        _objects.containsKey(objectId)) {
      return;
    }
    getObject(objectId, prefetchChildren: true).ignore();
  }
}

bool _isCollectibleScript(
  String? scriptUri,
  Set<String> scopedPackages,
  bool Function(String scriptUri)? includeScript,
) {
  if (scriptUri == null || scriptUri.isEmpty) return false;
  final Uri? uri = Uri.tryParse(scriptUri);
  if (uri == null || uri.scheme == 'evaluate' || uri.scheme == 'dart') {
    return false;
  }
  if (scopedPackages.isNotEmpty) {
    if (uri.scheme != 'package' || uri.pathSegments.isEmpty) return false;
    if (!scopedPackages.contains(uri.pathSegments.first)) return false;
  }
  return includeScript == null || includeScript(scriptUri);
}

Future<_GroupCoverage?> _collectIsolateGroup(
  VmService service,
  String isolateId, {
  required Set<String> scopedPackages,
  required bool Function(String scriptUri)? includeScript,
  required List<String> problems,
}) async {
  final hitMaps = <String, HitMap>{};
  try {
    final SourceReport report = await service.getSourceReport(
      isolateId,
      const [SourceReportKind.kCoverage, SourceReportKind.kBranchCoverage],
      forceCompile: true,
      reportLines: true,
      libraryFilters: scopedPackages.isEmpty
          ? null
          : [for (final pkg in scopedPackages) 'package:$pkg/'],
    );

    final List<ScriptRef> scripts = report.scripts ?? const <ScriptRef>[];
    final List<SourceReportRange> ranges =
        report.ranges ?? const <SourceReportRange>[];

    // Discover target scripts referenced by ranges in a single pass.
    final targetScriptRefs = <String, ScriptRef>{};
    for (final range in ranges) {
      final int? idx = range.scriptIndex;
      if (idx == null || idx < 0 || idx >= scripts.length) continue;
      final ScriptRef ref = scripts[idx];
      final String? id = ref.id;
      if (id != null &&
          _isCollectibleScript(ref.uri, scopedPackages, includeScript)) {
        targetScriptRefs.putIfAbsent(id, () => ref);
      }
    }

    // Pipelined prefetch: request every target Script immediately without
    // waiting, and chain Script -> Library -> Classes as each response arrives.
    final cache = _IsolateObjectCache(service, isolateId);
    targetScriptRefs.keys.forEach(cache.prefetch);

    final Map<String, Script> scriptsById = await cache.getTypedObjects<Script>(
      targetScriptRefs.keys,
    );

    final targetLibRefs = <String, LibraryRef>{};
    for (final range in ranges) {
      final int? idx = range.scriptIndex;
      if (idx == null || idx < 0 || idx >= scripts.length) continue;
      final Script? script = scriptsById[scripts[idx].id];
      final LibraryRef? libRef = script?.library;
      final String? libId = libRef?.id;
      if (libRef != null && libId != null) {
        targetLibRefs.putIfAbsent(libId, () => libRef);
      }
    }

    final Map<String, Library> librariesById = await cache
        .getTypedObjects<Library>(targetLibRefs.keys);

    final targetClassRefs = <String, ClassRef>{};
    for (final Library lib in librariesById.values) {
      final List<ClassRef> classes = lib.classes ?? const <ClassRef>[];
      for (final classRef in classes) {
        final String? id = classRef.id;
        if (id != null) targetClassRefs.putIfAbsent(id, () => classRef);
      }
    }

    final Map<String, Class> classesById = await cache.getTypedObjects<Class>(
      targetClassRefs.keys,
    );
    final classNamesById = <String, String>{
      for (final MapEntry<String, Class> entry in classesById.entries)
        if (entry.value.name case final String name) entry.key: name,
    };

    final processedLibs = <String>{};

    HitMap hitMapFor(String uri) => hitMaps.putIfAbsent(
      Uri.parse(uri).toString(),
      () => HitMap.empty(functionCoverage: true, branchCoverage: true),
    );

    Future<String> funcNameOf(FuncRef func, SourceLocation location) async {
      final String? name = func.name;
      if (name == null) return 'Function:${location.tokenPos}';
      final Object? owner = func.owner;
      if (owner is ClassRef) {
        String? ownerName = owner.name;
        final String? ownerId = owner.id;
        if ((ownerName == null || ownerName.isEmpty) && ownerId != null) {
          final String? cached = classNamesById[ownerId];
          if (cached != null) {
            ownerName = cached;
          } else if (!classesById.containsKey(ownerId)) {
            final Obj obj = await cache.getObject(ownerId);
            if (obj is Class) {
              classesById[ownerId] = obj;
              final String? clsName = obj.name;
              if (clsName != null) {
                ownerName = clsName;
                classNamesById[ownerId] = clsName;
              }
            }
          }
        }
        if (ownerName != null) return '$ownerName.$name';
      }
      return name;
    }

    Future<void> processFuncRef(FuncRef funcRef) async {
      if ((funcRef.implicit ?? false) || (funcRef.isAbstract ?? false)) return;
      var resolved = funcRef;
      SourceLocation? location = resolved.location;
      if (location == null && funcRef.id != null) {
        final Obj obj = await cache.getObject(funcRef.id!);
        if (obj is! Func) return;
        if ((obj.implicit ?? false) || (obj.isAbstract ?? false)) return;
        resolved = obj;
        location = obj.location;
      }
      if (location == null) return;
      final ScriptRef? locScript = location.script;
      if (locScript == null) return;

      String? locUri = locScript.uri;
      int? line = location.line;
      if (locUri == null || locUri.isEmpty || line == null) {
        final int? tokenPos = location.tokenPos;
        if (line == null && (tokenPos == null || tokenPos < 0)) return;
        final String? locScriptId = locScript.id;
        if (locScriptId == null) return;
        Script? targetScript = scriptsById[locScriptId];
        if (targetScript == null) {
          final Obj obj = await cache.getObject(locScriptId);
          if (obj is! Script) return;
          targetScript = obj;
          scriptsById[locScriptId] = targetScript;
        }
        if (locUri == null || locUri.isEmpty) locUri = targetScript.uri;
        if (line == null && tokenPos != null) {
          line = targetScript.getLineNumberFromTokenPos(tokenPos);
        }
      }
      if (locUri == null || locUri.isEmpty || line == null) return;
      if (!_isCollectibleScript(locUri, scopedPackages, includeScript)) return;
      hitMapFor(locUri).funcNames![line] = await funcNameOf(resolved, location);
    }

    for (final range in ranges) {
      final int? idx = range.scriptIndex;
      if (idx == null || idx < 0 || idx >= scripts.length) continue;
      final ScriptRef scriptRef = scripts[idx];
      if (!_isCollectibleScript(scriptRef.uri, scopedPackages, includeScript)) {
        continue;
      }
      final Script? script = scriptRef.id == null
          ? null
          : scriptsById[scriptRef.id];
      if (script == null) continue;

      final HitMap hits = hitMapFor(scriptRef.uri!);
      final LibraryRef? libRef = script.library;
      final String? libId = libRef?.id;
      if (libId != null && processedLibs.add(libId)) {
        final Library? lib = librariesById[libId];
        if (lib != null) {
          final List<FuncRef> libFuncs = lib.functions ?? const <FuncRef>[];
          for (final funcRef in libFuncs) {
            await processFuncRef(funcRef);
          }
          final List<ClassRef> libClasses = lib.classes ?? const <ClassRef>[];
          for (final classRef in libClasses) {
            final Class? cls = classRef.id == null
                ? null
                : classesById[classRef.id];
            final List<FuncRef> clsFuncs = cls?.functions ?? const <FuncRef>[];
            for (final funcRef in clsFuncs) {
              await processFuncRef(funcRef);
            }
          }
        }
      }

      final SourceReportCoverage? coverage = range.coverage;
      if (coverage == null) continue;
      final List<int> covHits = coverage.hits ?? const <int>[];
      for (final line in covHits) {
        hits.lineHits[line] = (hits.lineHits[line] ?? 0) + 1;
        if (hits.funcNames!.containsKey(line)) {
          hits.funcHits![line] = (hits.funcHits![line] ?? 0) + 1;
        }
      }
      final List<int> covMisses = coverage.misses ?? const <int>[];
      for (final line in covMisses) {
        hits.lineHits.putIfAbsent(line, () => 0);
      }
      for (final int line in hits.funcNames!.keys) {
        hits.funcHits!.putIfAbsent(line, () => 0);
      }

      final SourceReportCoverage? branches = range.branchCoverage;
      if (branches != null) {
        final List<int> brHits = branches.hits ?? const <int>[];
        for (final line in brHits) {
          hits.branchHits![line] = (hits.branchHits![line] ?? 0) + 1;
        }
        final List<int> brMisses = branches.misses ?? const <int>[];
        for (final line in brMisses) {
          hits.branchHits!.putIfAbsent(line, () => 0);
        }
      }
    }
    // Hits say themselves that there was a function to count.
    final _LoadedScope loaded = hitMaps.isNotEmpty
        ? (hadLibrary: true, hadFunctions: true)
        : await _loadedScope(
            service,
            isolateId,
            inScope: (String? uri) =>
                _isCollectibleScript(uri, scopedPackages, includeScript),
          );
    return (hitMaps: hitMaps, loaded: loaded);
  } on SentinelException {
    problems.add(
      'ERROR: Isolate $isolateId exited before coverage was collected.',
    );
    return null;
  }
}

Future<void> _waitForIsolatesAndCollect(
  VmService service,
  List<String> problems,
  Future<void> Function(String isolateId) onCollect, {
  bool runnerIsRoot = false,
}) async {
  final groups = <String, _IsolateGroupState>{};
  final pendingCollections = <Future<void>>{};
  var numIsolates = 0;
  var finishedListening = false;
  IsolateRef? mainIsolate;
  var hasMainIsolate = false;
  String? runnerGroupId;
  final done = Completer<void>();

  String groupIdOf(IsolateRef ref) {
    final String? groupId = ref.isolateGroupId;
    if (groupId != null && groupId.isNotEmpty) return groupId;
    return ref.id ?? '';
  }

  bool isRunnerGroup(String groupId) =>
      runnerIsRoot && runnerGroupId != null && groupId == runnerGroupId;

  _IsolateGroupState groupOf(IsolateRef ref) =>
      groups[groupIdOf(ref)] ??= _IsolateGroupState();

  void onStart(IsolateRef ref) {
    if (finishedListening) return;
    groupOf(ref).start(ref);
    numIsolates++;
    if (!hasMainIsolate && ref.name == 'main') {
      mainIsolate = ref;
      hasMainIsolate = true;
      runnerGroupId = groupIdOf(ref);
    }
  }

  Future<void> onPause(IsolateRef ref) async {
    if (finishedListening) return;
    final String groupId = groupIdOf(ref);
    final _IsolateGroupState group = groupOf(ref)..pause(ref);
    if (ref.id == mainIsolate?.id) {
      if (!done.isCompleted) done.complete();
      return;
    }
    final bool isLastInGroup = group.running.isEmpty;
    if (isLastInGroup) group.collected = true;
    Future<void>? task;
    try {
      if (isLastInGroup && !isRunnerGroup(groupId) && ref.id != null) {
        task = onCollect(ref.id!);
        pendingCollections.add(task);
        await task;
      }
    } finally {
      pendingCollections.remove(task);
      group.exit(ref);
      if (!finishedListening && ref.id != null) {
        try {
          await service.resume(ref.id!);
        } on SentinelException {
          // The isolate has exited and been collected.
        } on RPCError catch (e) {
          if (e.code != RPCErrorKind.kIsolateMustBePaused.code) rethrow;
        }
      }
    }
  }

  void onExit(IsolateRef ref) {
    if (finishedListening) return;
    final String groupId = groupIdOf(ref);
    final _IsolateGroupState group = groupOf(ref)..exit(ref);
    numIsolates--;
    if (group.running.isEmpty &&
        group.paused.isEmpty &&
        !group.collected &&
        !isRunnerGroup(groupId)) {
      problems.add(
        'ERROR: An isolate exited without pausing, causing coverage data to be '
        'lost for group ${ref.isolateGroupId ?? ref.id}.',
      );
    }
    if (ref.id == mainIsolate?.id) {
      mainIsolate = null;
      if (!done.isCompleted) done.complete();
    } else if (!hasMainIsolate && numIsolates == 0) {
      if (!done.isCompleted) done.complete();
    }
  }

  final started = <String>{};
  final paused = <String, Future<void>>{};
  final exited = <String>{};

  void handleStart(IsolateRef ref) {
    final String? id = ref.id;
    if (id != null && started.add(id)) onStart(ref);
  }

  Future<void> handlePause(IsolateRef ref) async {
    try {
      handleStart(ref);
    } finally {
      final String? id = ref.id;
      if (id != null) await (paused[id] ??= onPause(ref));
    }
  }

  Future<void> handleExit(IsolateRef ref) async {
    handleStart(ref);
    final String? id = ref.id;
    if (id != null && exited.add(id)) {
      try {
        await (paused[id] ??= Future<void>.value());
      } finally {
        onExit(ref);
      }
    }
  }

  final buffer = Queue<Event>();
  var flushed = false;
  Future<void> dispatchEvent(Event event) async {
    final IsolateRef? ref = event.isolate;
    if (ref == null) return;
    switch (event.kind) {
      case EventKind.kIsolateStart:
        handleStart(ref);
      case EventKind.kPauseExit:
        await handlePause(ref);
      case EventKind.kIsolateExit:
        await handleExit(ref);
    }
  }

  Future<void> enqueue(Event event) async {
    try {
      if (flushed) {
        await dispatchEvent(event);
      } else {
        buffer.add(event);
      }
    } on Object catch (e, st) {
      if (!done.isCompleted) done.completeError(e, st);
    }
  }

  final StreamSubscription<Event> isoSub = service.onIsolateEvent.listen(
    enqueue,
  );
  final StreamSubscription<Event> dbgSub = service.onDebugEvent.listen(enqueue);
  try {
    await service.streamListen(EventStreams.kIsolate);
    await service.streamListen(EventStreams.kDebug);

    final VM vm = await service.getVM();
    final List<IsolateRef> isolates = vm.isolates ?? const <IsolateRef>[];
    // Register all live isolates first so `mainIsolate` and `runnerGroupId`
    // are known before any isolate's `PauseExit` is handled.
    isolates.forEach(handleStart);
    for (final ref in isolates) {
      final String? id = ref.id;
      if (id == null) continue;
      try {
        final Isolate iso = await service.getIsolate(id);
        if (iso.pauseEvent?.kind == EventKind.kPauseExit) {
          await handlePause(ref);
        }
      } on SentinelException {
        await handleExit(ref);
      }
    }
    while (buffer.isNotEmpty) {
      await dispatchEvent(buffer.removeFirst());
    }
    flushed = true;

    await done.future;
    finishedListening = true;

    final List<Future<void>> tasks = pendingCollections.toList();
    for (final MapEntry<String, _IsolateGroupState> entry in groups.entries) {
      if (isRunnerGroup(entry.key)) continue;
      final _IsolateGroupState group = entry.value;
      if (!group.collected) {
        group.collected = true;
        final IsolateRef? iso =
            group.paused.firstOrNull ?? group.running.firstOrNull;
        if (iso?.id != null) tasks.add(onCollect(iso!.id!));
      }
    }
    await Future.wait(tasks);

    final String? mainId = mainIsolate?.id;
    if (mainId != null) {
      try {
        await service.resume(mainId);
      } on RPCError {
        // The VM Service has already shut down.
      } on SentinelException {
        // The isolate has already exited.
      }
    }
  } finally {
    await isoSub.cancel();
    await dbgSub.cancel();
  }
}

class _IsolateGroupState {
  final Set<IsolateRef> running = <IsolateRef>{};
  final Set<IsolateRef> paused = <IsolateRef>{};
  bool collected = false;

  void start(IsolateRef iso) {
    paused.remove(iso);
    running.add(iso);
  }

  void pause(IsolateRef iso) {
    running.remove(iso);
    paused.add(iso);
  }

  void exit(IsolateRef iso) {
    running.remove(iso);
    paused.remove(iso);
  }
}
