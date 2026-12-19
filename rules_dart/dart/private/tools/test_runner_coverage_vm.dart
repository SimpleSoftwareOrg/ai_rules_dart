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
  List<String> problems,
  CoverageInputs? inputs,
});

/// Outcome of [collectCoverageFromService]: merged hit maps keyed by script
/// URI, any isolate errors, and the number of isolate groups collected.
typedef ServiceCoverage = ({
  Map<String, HitMap> hitMaps,
  List<String> problems,
  int isolatesCollected,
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
      resolveSource: _config.resolveSource,
    );
    final String? error = result.error;
    if (error != null) return _failed(vmCode, error);
    File(_config.output).writeAsStringSync(result.lcov);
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
      problems: [e.message],
      inputs: null,
    );
  } on Exception catch (e) {
    return (
      hitMaps: null,
      isolatesCollected: 0,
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

  await _waitForIsolatesAndCollect(service, problems, (String isolateId) async {
    final Map<String, HitMap>? groupHits = await _collectIsolateGroup(
      service,
      isolateId,
      scopedPackages: scopedPackages,
      includeScript: includeScript,
      problems: problems,
    );
    if (groupHits != null) {
      isolatesCollected++;
      hitMaps.merge(groupHits);
    }
  }, runnerIsRoot: runnerIsRoot);

  return (
    hitMaps: hitMaps,
    problems: problems,
    isolatesCollected: isolatesCollected,
  );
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

Future<List<R>> _mapBatched<T, R>(
  Iterable<T> items,
  Future<R> Function(T) fn, {
  int concurrency = 16,
}) async {
  final List<T> list = items.toList();
  final results = <R>[];
  for (var i = 0; i < list.length; i += concurrency) {
    final int end = i + concurrency < list.length
        ? i + concurrency
        : list.length;
    results.addAll(
      await Future.wait([for (var j = i; j < end; j++) fn(list[j])]),
    );
  }
  return results;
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

Future<Map<String, HitMap>?> _collectIsolateGroup(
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

    // Batch-fetch only the target Scripts, then their Libraries, then Classes.
    final scriptsById = <String, Script>{};
    if (targetScriptRefs.isNotEmpty) {
      final List<Script?> fetchedScripts = await _mapBatched(
        targetScriptRefs.values,
        (ScriptRef ref) async {
          final Obj obj = await service.getObject(isolateId, ref.id!);
          return obj is Script ? obj : null;
        },
      );
      for (final script in fetchedScripts) {
        final String? id = script?.id;
        if (script != null && id != null) scriptsById[id] = script;
      }
    }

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

    final librariesById = <String, Library>{};
    if (targetLibRefs.isNotEmpty) {
      final List<Library?> fetchedLibs = await _mapBatched(
        targetLibRefs.values,
        (LibraryRef ref) async {
          final Obj obj = await service.getObject(isolateId, ref.id!);
          return obj is Library ? obj : null;
        },
      );
      for (final lib in fetchedLibs) {
        final String? id = lib?.id;
        if (lib != null && id != null) librariesById[id] = lib;
      }
    }

    final targetClassRefs = <String, ClassRef>{};
    for (final Library lib in librariesById.values) {
      final List<ClassRef> classes = lib.classes ?? const <ClassRef>[];
      for (final classRef in classes) {
        final String? id = classRef.id;
        if (id != null) targetClassRefs.putIfAbsent(id, () => classRef);
      }
    }

    final classesById = <String, Class>{};
    final classNamesById = <String, String>{};
    if (targetClassRefs.isNotEmpty) {
      final List<Class?> fetchedClasses = await _mapBatched(
        targetClassRefs.values,
        (ClassRef ref) async {
          final Obj obj = await service.getObject(isolateId, ref.id!);
          return obj is Class ? obj : null;
        },
      );
      for (final cls in fetchedClasses) {
        final String? id = cls?.id;
        if (cls != null && id != null) {
          classesById[id] = cls;
          final String? name = cls.name;
          if (name != null) classNamesById[id] = name;
        }
      }
    }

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
            final Obj obj = await service.getObject(isolateId, ownerId);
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
        final Obj obj = await service.getObject(isolateId, funcRef.id!);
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
          final Obj obj = await service.getObject(isolateId, locScriptId);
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
    return hitMaps;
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
