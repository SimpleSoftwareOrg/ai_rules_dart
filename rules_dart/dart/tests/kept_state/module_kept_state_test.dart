/// Compares a `DartKernel` worker over random series of compiles with new
/// processes (see `//dart/private/late_read`).
library;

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
  Future<Answer> ask(Request request, {Request? seen, bool old = false}) =>
      _worker.ask(request, seen: seen, old: old);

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
  Future<Answer> ask(Request request, {Request? seen, bool old = false}) async {
    await _worker.restart();
    return await super.ask(request, seen: seen, old: old);
  }
}

/// Serves what it kept for the inputs of the request before.
final class _OldDigests extends _Around {
  _OldDigests(super._worker);

  Request? _before;

  @override
  Future<Answer> ask(Request request, {Request? seen, bool old = false}) {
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
    );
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
    int minServedPercent = 33,
    List<String> flags = const ['--keep-module-min-sources=1'],
    KeptWorker Function(KeptWorker worker)? as,
    void Function(String line)? onTiming,
    bool inSandbox = false,
    bool cancels = true,
    bool dies = true,
    bool dropsOnCancel = false,
  }) => sameAsFresh(
    start: () async {
      final KeptWorker worker = await ProcessWorker.start(
        action,
        servedIn: RegExp(r' reused=(\d+)'),
        flags: flags,
        onTiming: onTiming,
        inSandbox: inSandbox,
        timingSubject: ModuleEdits.labelOf,
        cancelRequest: ModuleEdits.forCancel,
        includeStaticDigests: true,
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
    // Module compiles in this test pass all own sources without a dep closure.
    allowUnused: true,
    // `module_compiler` drops its kept module on a late save by design, so
    // the put-back request rebuilds fresh instead of reusing it.
    dropsOnLate: true,
    dropsOnCancel: dropsOnCancel,
    minServedPercent: minServedPercent,
    // Changing `moduleKey` (language version, defines, or active module)
    // intentionally compiles fresh; still require these edits to change output.
    freshEdits: const {'langVersion', 'define', 'switchModule'},
  );

  Matcher fails(String why) => throwsA(
    isA<KeptStateFailure>().having((e) => e.message, 'message', contains(why)),
  );

  test('seed 5', () => run(5));

  test('seed 13, in a sandbox', () => run(13, inSandbox: true));

  test('with room for few modules (eviction)', () async {
    var evicted = 0;
    await run(
      14,
      minServedPercent: 25,
      // Cancelled requests use a distinct moduleId (`cancel_N`), which under
      // the tight eviction budget legitimately evicts the active module.
      dropsOnCancel: true,
      // Five sources × 150 KB = 750 KB each: two fit in 2 MB, a third
      // (the other module or a cancelled request) evicts the LRU module.
      flags: const [
        '--keep-module-min-sources=1',
        '--module-budget-mb=2',
        '--module-kb-per-source=150',
      ],
      onTiming: (line) {
        final RegExpMatch? m = RegExp(r' evicted=(\d+)').firstMatch(line);
        if (m != null) evicted += int.parse(m[1]!);
      },
    );
    expect(evicted, greaterThan(0), reason: 'no modules were evicted');
  });

  test('digests of before the edit are found out', () {
    expect(run(9, as: _OldDigests.new), fails('fails after these steps'));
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
        '"rootUri":"../../../../../$srcDir","packageUri":"lib/",'
        '"languageVersion":"$version"}]}';
    Request req(String version) => (
      arguments: [
        '--target',
        info.target,
        '--dart-sdk-summary',
        info.platformPath,
        '--packages-file',
        pkgConfig,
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
    // Warm the worker with 3.11.
    expect((await worker.ask(req('3.11'))).exitCode, 0);
    // Bazel saw 3.5; before reading, package_config.json is saved as 3.11.
    expect((await worker.ask(req('3.11'), seen: req('3.5'))).exitCode, 0);
    // Restore 3.5: the kept module must have been dropped, matching fresh.
    final Answer kept = await worker.ask(req('3.5'));
    final Answer fresh = await worker.fresh(req('3.5'));
    expect(kept.exitCode, fresh.exitCode, reason: kept.log);
    expect(kept.outputs, fresh.outputs);
  });
}
