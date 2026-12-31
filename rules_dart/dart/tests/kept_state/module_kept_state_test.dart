/// Compares a `DartKernel` worker over random series of compiles with new
/// processes (see `//dart/private/late_read`), including three dependent
/// modules (`base -> mid -> top`) with outlines under `bazel-out/`.
library;

import 'dart:convert' show json;

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart';
import 'package:late_read_driver/process_worker.dart';
import 'package:test/test.dart';

import 'module_edits.dart';

/// A worker with a fault around it.
base class _Around implements KeptWorker {
  _Around(this._worker);

  final KeptWorker _worker;

  @override
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  }) => _worker.ask(request, seen: seen, old: old, aged: aged);

  @override
  Future<Answer> fresh(Request request) => _worker.fresh(request);

  @override
  int get served => _worker.served;

  @override
  Future<void> idle() => _worker.idle();

  @override
  Future<void> cancel(Request request, {Request? seen}) =>
      _worker.cancel(request, seen: seen);

  @override
  Future<void> kill() => _worker.kill();

  @override
  Future<void> restart() => _worker.restart();

  @override
  Future<void> close() => _worker.close();
}

/// Forgets everything before each request.
final class _Forgets extends _Around {
  _Forgets(super._worker);

  @override
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  }) async {
    await _worker.restart();
    return await super.ask(request, seen: seen, old: old, aged: aged);
  }
}

/// Serves what it kept for the inputs of the request before.
final class _OldDigests extends _Around {
  _OldDigests(super._worker);

  Request? _before;

  @override
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  }) {
    final Map<String, String>? prev = _before?.files;
    _before = request;
    return _worker.ask(
      request,
      seen: (
        arguments: request.arguments,
        files: {...request.files, ...?prev},
        outputs: request.outputs,
        unusedInputs: request.unusedInputs,
      ),
      aged: aged,
    );
  }
}

/// Replaces virtual `dep_src/*` entries in a request's `files` with real
/// compiled dependency outlines below `bazel-out/cfg/`, memoized by source
/// content.
final class _WithDepOutlines extends _Around {
  _WithDepOutlines(super._worker, {required this.action, required this.info});

  final WorkerAction action;
  final ({String platformPath, String target, String scheme}) info;
  final Map<String, Map<String, String>> _outlineCache = {};
  ProcessWorker? _baseBuilder;
  ProcessWorker? _midBuilder;

  Future<ProcessWorker> _getBuilder(String module) async {
    Future<ProcessWorker> start() => ProcessWorker.start(
      action,
      servedIn: RegExp(r' hits=(\d+)'),
      flags: const [
        '--keep-module-min-sources=0',
        '--keep-edited-min-sources=0',
      ],
      timingSubject: ModuleEdits.labelOf,
      includeStaticDigests: true,
    );
    if (module == 'base') return _baseBuilder ??= await start();
    return _midBuilder ??= await start();
  }

  Future<Map<String, String>> _buildOutline(
    String module,
    String pkgConfig,
    Map<String, String> sources,
    List<String> depModules,
    Map<String, String> depOutlines,
  ) async {
    final String key = json.encode({
      'module': module,
      'pkg': pkgConfig,
      'src': Map.fromEntries(
        sources.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
      ),
      'deps': Map.fromEntries(
        depOutlines.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
      ),
    });
    if (_outlineCache[key] case final cached?) return cached;
    final Request req = ModuleEdits.buildCompileRequest(
      module: module,
      platformPath: info.platformPath,
      target: info.target,
      scheme: info.scheme,
      packageConfig: pkgConfig,
      sources: sources,
      depModules: depModules,
      defineOn: false,
      depFiles: depOutlines,
    );
    final Answer answer = await (await _getBuilder(module)).ask(req);
    if (answer.exitCode != 0) {
      throw StateError('failed to build dep $module: ${answer.log}');
    }
    final srcPrefix = '${ModuleEdits.outDir(module)}/outline/';
    final dstPrefix = '${ModuleEdits.outlineDir(module)}/';
    final outline = <String, String>{};
    for (final MapEntry(:key, :value) in answer.outputs.entries) {
      if (!key.startsWith(srcPrefix)) continue;
      final String rel = key.substring(srcPrefix.length);
      if (rel.startsWith('sources/') &&
          (rel.startsWith('sources/file:') || rel.contains(':'))) {
        throw StateError('non-portable staged source in outline: $rel');
      }
      outline['$dstPrefix$rel'] = value;
    }
    _outlineCache[key] = outline;
    return outline;
  }

  Future<Request> _materialize(Request request) async {
    if (!request.files.keys.any((k) => k.startsWith(depSourcePrefix))) {
      return request;
    }
    final files = <String, String>{};
    String? basePkg;
    String? midPkg;
    final baseSrc = <String, String>{};
    final midSrc = <String, String>{};
    for (final MapEntry(:key, :value) in request.files.entries) {
      if (!key.startsWith(depSourcePrefix)) {
        files[key] = value;
      } else if (key == '${depSourcePrefix}base.pkg') {
        basePkg = value;
      } else if (key == '${depSourcePrefix}mid.pkg') {
        midPkg = value;
      } else if (key.startsWith('${depSourcePrefix}base/lib/')) {
        baseSrc[key.substring('${depSourcePrefix}base/lib/'.length)] = value;
      } else if (key.startsWith('${depSourcePrefix}mid/lib/')) {
        midSrc[key.substring('${depSourcePrefix}mid/lib/'.length)] = value;
      }
    }
    if (basePkg != null) {
      final Map<String, String> baseOut = await _buildOutline(
        'base',
        basePkg,
        baseSrc,
        const [],
        const {},
      );
      files.addAll(baseOut);
      if (midPkg != null) {
        files.addAll(
          await _buildOutline('mid', midPkg, midSrc, const ['base'], baseOut),
        );
      }
    }
    return (
      arguments: request.arguments,
      files: files,
      outputs: request.outputs,
      unusedInputs: request.unusedInputs,
    );
  }

  @override
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  }) async {
    final Request mat = await _materialize(request);
    final Request? matSeen = seen == null ? null : await _materialize(seen);
    return await super.ask(mat, seen: matSeen, old: old, aged: aged);
  }

  @override
  Future<Answer> fresh(Request request) async =>
      await super.fresh(await _materialize(request));

  @override
  Future<void> cancel(Request request, {Request? seen}) async {
    final Request mat = await _materialize(request);
    final Request? matSeen = seen == null ? null : await _materialize(seen);
    return await super.cancel(mat, seen: matSeen);
  }

  @override
  Future<void> close() async {
    await _baseBuilder?.close();
    await _midBuilder?.close();
    await super.close();
  }
}

void main(List<String> arguments) {
  final WorkerAction action = WorkerAction.read(arguments.single)
      .singleWhere((action) => action.mnemonic == 'DartKernel');
  final ({String platformPath, String target, String scheme}) info =
      ModuleEdits.fromAction(action.requestArguments);

  Future<void> run(
    int seed, {
    int steps = 80,
    int atLeast = 1,
    int minServedPercent = 20,
    List<String> flags = const ['--keep-module-min-sources=1'],
    KeptWorker Function(KeptWorker worker)? as,
    void Function(String line)? onTiming,
    bool inSandbox = false,
    bool cancels = true,
    bool dies = true,
    bool dropsOnCancel = false,
  }) => sameAsFresh(
    start: () async {
      final KeptWorker raw = await ProcessWorker.start(
        action,
        servedIn: RegExp(r' reused=(\d+)'),
        flags: flags,
        onTiming: onTiming,
        inSandbox: inSandbox,
        timingSubject: ModuleEdits.labelOf,
        cancelRequest: ModuleEdits.forCancel,
        includeStaticDigests: true,
      );
      final KeptWorker worker = _WithDepOutlines(
        raw,
        action: action,
        info: info,
      );
      return as == null ? worker : as(worker);
    },
    edits: () => ModuleEdits(
      seed,
      platformPath: info.platformPath,
      target: info.target,
      scheme: info.scheme,
    ),
    seed: seed,
    steps: steps,
    atLeast: atLeast,
    cancels: cancels,
    dies: dies,
    allowUnused: true,
    dropsOnLate: true,
    dropsOnCancel: dropsOnCancel,
    minServedPercent: minServedPercent,
    freshEdits: const {
      'langVersion',
      'define',
      'partOfTwo',
      'depOutline',
      'depConst',
      'depFile',
      'depRename',
      'switchModule',
    },
  );

  Matcher fails(String why) => throwsA(
    isA<KeptStateFailure>().having((e) => e.message, 'message', contains(why)),
  );

  test('seed 5', () => run(5, steps: 120));

  test('seed 13, in a sandbox', () => run(13, steps: 120, inSandbox: true));

  test('with room for few modules (eviction)', () async {
    var evicted = 0;
    await run(
      22,
      steps: 120,
      minServedPercent: 15,
      cancels: false,
      // `top` (7 x 200 KB = 1.4 MB) + `mid` (0.4 MB) + `base` (0.4-0.6 MB)
      // exceed 2 MB, so switching modules forces deterministic LRU eviction.
      flags: const [
        '--keep-module-min-sources=1',
        '--module-budget-mb=2',
        '--module-kb-per-source=200',
      ],
      onTiming: (line) {
        final RegExpMatch? m = RegExp(r' evicted=(\d+)').firstMatch(line);
        if (m != null) evicted += int.parse(m[1]!);
      },
    );
    expect(evicted, greaterThan(0), reason: 'no modules were evicted');
  });

  test('digests of before the edit are found out', () {
    expect(
      run(9, as: _OldDigests.new),
      throwsA(
        isA<KeptStateFailure>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('fails after these steps'),
            isNot(contains('no answer:')),
            matches(RegExp('from byte|messages|exit code')),
          ),
        ),
      ),
    );
  });

  test('a worker that forgets everything proves nothing', () {
    expect(
      run(9, as: _Forgets.new),
      fails('what the worker keeps was never used'),
    );
  });

  test('a worker that keeps no modules proves nothing', () {
    expect(
      run(
        9,
        flags: const [
          '--keep-module-min-sources=0',
          '--keep-edited-min-sources=0',
        ],
      ),
      fails('what the worker keeps was never used'),
    );
  });

  test('a bazel-out package_config.json saved late is not kept', () async {
    final KeptWorker worker = await ProcessWorker.start(
      action,
      servedIn: RegExp(r' reused=(\d+)'),
      flags: const ['--keep-module-min-sources=1'],
      timingSubject: ModuleEdits.labelOf,
      cancelRequest: ModuleEdits.forCancel,
      includeStaticDigests: true,
    );
    addTearDown(worker.close);
    const outDir = 'bazel-out/cfg/bin/kept_state/pkg_out';
    const srcDir = 'dart/tests/kept_state/pkg_out';
    const pkgConfig = '$outDir/package_config.json';
    const srcA = '$srcDir/lib/a.dart';
    const srcB = '$srcDir/lib/b.dart';
    String config(String version) =>
        '{"configVersion":2,"packages":[{"name":"pkg_out",'
        '"rootUri":"${info.scheme}:///$srcDir/","packageUri":"lib/",'
        '"languageVersion":"$version"}]}';
    Request req(String version) => (
      arguments: [
        '--target',
        info.target,
        '--dart-sdk-summary',
        info.platformPath,
        '--packages-file',
        pkgConfig,
        '--multi-root',
        '.',
        '--multi-root-scheme',
        info.scheme,
        '--target-label',
        '//dart/tests/kept_state:pkg_out',
        '--source',
        'package:pkg_out/a.dart',
        '--input-source',
        srcA,
        '--source',
        'package:pkg_out/b.dart',
        '--input-source',
        srcB,
        '--output',
        '$outDir/kmod',
        '--output-outline',
        '$outDir/outline',
        '--excluded-output',
        '$outDir/excluded.txt',
        '--unused-inputs-list',
        '$outDir/unused.txt',
      ],
      files: {
        pkgConfig: config(version),
        srcA: 'int valueA() => 1;\n',
        srcB: "import 'a.dart';\nint valueB() => valueA() + 1;\n",
      },
      outputs: const {
        '$outDir/kmod': true,
        '$outDir/outline': true,
        '$outDir/excluded.txt': false,
        '$outDir/unused.txt': false,
      },
      unusedInputs: '$outDir/unused.txt',
    );
    expect((await worker.ask(req('3.11'))).exitCode, 0);
    expect((await worker.ask(req('3.11'), seen: req('3.5'))).exitCode, 0);
    final Answer kept = await worker.ask(req('3.5'));
    final Answer fresh = await worker.fresh(req('3.5'));
    expect(kept.exitCode, fresh.exitCode, reason: kept.log);
    expect(kept.outputs, fresh.outputs);
  });
}
