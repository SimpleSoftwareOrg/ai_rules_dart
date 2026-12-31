/// Compares a `DartKernelLink` worker over random series of links with new
/// processes (see `//dart/private/late_read`).
library;

import 'dart:io' show Platform;
import 'dart:math' show Random;

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart';
import 'package:late_read_driver/process_worker.dart';
import 'package:test/test.dart';

import 'link_edits.dart';

/// Whether this is the long run of the night, with a seed of its own.
final bool _isNight = Platform.environment['KEPT_STATE'] == 'night';

/// The seed of a night to repeat.
final String? _seed = Platform.environment['KEPT_STATE_SEED'];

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
    final Map<String, String>? old = _before?.files;
    _before = request;
    return _worker.ask(
      request,
      seen: (
        arguments: request.arguments,
        files: {...request.files, ...?old},
        outputs: request.outputs,
        unusedInputs: request.unusedInputs,
      ),
      aged: aged,
    );
  }
}

void main(List<String> arguments) {
  final WorkerAction action = WorkerAction.read(arguments.single)
      .singleWhere((action) => action.mnemonic == 'DartKernelLink');

  Future<void> run(
    int seed, {
    int steps = 100,
    int large = 1,
    int atLeast = 3,
    List<String> flags = const [],
    KeptWorker Function(KeptWorker worker)? as,
    void Function(String line)? onTiming,
    bool inSandbox = false,
    bool restarts = true,
  }) => sameAsFresh(
    start: () async {
      final KeptWorker worker = await ProcessWorker.start(
        action,
        servedIn: RegExp(r' hits=(\d+)'),
        flags: flags,
        onTiming: onTiming,
        inSandbox: inSandbox,
      );
      return as == null ? worker : as(worker);
    },
    edits: () => LinkEdits(seed, large: large),
    seed: seed,
    steps: steps,
    atLeast: atLeast,
    restarts: restarts,
  );

  /// The kernels of three modules take 0.2 to 0.4 MB each, and the worker may
  /// keep 1 MB.
  Future<void> runCrowded(int seed, {required int steps, int? atLeast}) async {
    var evicted = 0;
    await run(
      seed,
      steps: steps,
      large: 16000,
      atLeast: atLeast ?? 3,
      flags: const ['--max-cache-mb=1'],
      onTiming: (line) =>
          evicted += int.parse(RegExp(r' evicted=(\d+)').firstMatch(line)![1]!),
    );
    expect(evicted, greaterThan(steps ~/ 4), reason: 'too few evictions');
  }

  Matcher fails(String why) => throwsA(
    isA<KeptStateFailure>().having((e) => e.message, 'message', contains(why)),
  );

  if (_isNight) {
    final int seed = int.parse(_seed ?? '${Random().nextInt(1 << 32)}');
    group('at night:', () {
      test('seed $seed', () => run(seed, steps: 1600));
      test('seed $seed, in a sandbox', () {
        return run(seed, steps: 1600, inSandbox: true);
      });
      test('seed $seed, one long life', () {
        return run(seed, steps: 400, restarts: false);
      });
      test('seed $seed, with room for few kernels', () {
        return runCrowded(seed, steps: 400);
      });
      // Waits for the worker's own 'worker: idle step' event instead of 40 s.
      test('after idle steps', () => run(9));
    }, timeout: const Timeout(Duration(minutes: 25)));
    return;
  }

  // Together they find each of 28 planted faults, most of them all three: what
  // is served without a look at its digest or kept without a look at whether it
  // is what Bazel saw, also only right after a pause, a restart or a failure.
  //
  // About one seed in six fails as a kind of edit or of request comes too
  // rarely. After a change to the edits choose others, by the faults they find.
  for (final seed in const [5, 13, 17]) {
    test('seed $seed', () => run(seed));
  }

  // There a late file can look older than the request.
  for (final seed in const [2, 19]) {
    test('seed $seed, in a sandbox', () => run(seed, inSandbox: true));
  }

  test('an output folder is emptied before each request', () async {
    final KeptWorker worker = await ProcessWorker.start(
      action,
      servedIn: RegExp(r' hits=(\d+)'),
    );
    addTearDown(worker.close);
    final Request request = LinkEdits(1).now;
    final Answer answer = await worker.ask((
      arguments: request.arguments,
      files: {...request.files, 'bazel-out/left/old': 'of the request before'},
      outputs: {...request.outputs, 'bazel-out/left': true},
      unusedInputs: null,
    ));
    expect(answer.outputs.keys, isNot(contains('bazel-out/left/old')));
    expect(answer.outputs, hasLength(2));
  });

  test('a folder that is named as a file is refused', () async {
    final KeptWorker worker = await ProcessWorker.start(
      action,
      servedIn: RegExp(r' hits=(\d+)'),
    );
    addTearDown(worker.close);
    final Request request = LinkEdits(1).now;
    await expectLater(
      worker.ask((
        arguments: request.arguments,
        files: {...request.files, 'bazel-out/left/file': 'in a folder'},
        outputs: {...request.outputs, 'bazel-out/left': false},
        unusedInputs: null,
      )),
      throwsA(isA<StateError>()),
    );
  });

  test('a file that the request does not name is refused', () async {
    final KeptWorker worker = await ProcessWorker.start(
      action,
      servedIn: RegExp(r' hits=(\d+)'),
    );
    addTearDown(worker.close);
    final Request request = LinkEdits(1).now;
    await expectLater(
      worker.ask((
        arguments: request.arguments,
        files: request.files,
        outputs: const {'bazel-out/another': false},
        unusedInputs: null,
      )),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('the request does not name it'),
        ),
      ),
    );
  });

  test('digests of before the edit are found out', () {
    expect(run(9, as: _OldDigests.new), fails('fails after these steps'));
  });

  // Short, as it costs more than all the others. It finds a worker that serves
  // the wrong bytes once it threw something out.
  test('with room for few kernels', () {
    return runCrowded(22, steps: 50, atLeast: 2);
  });

  test('a worker that forgets everything proves nothing', () {
    expect(
      run(9, as: _Forgets.new),
      fails('what the worker keeps was never used'),
    );
  });

  test('a worker that keeps nothing proves nothing', () {
    expect(
      run(9, flags: const ['--max-cache-mb=0']),
      fails('what the worker keeps was never used'),
    );
  });
}
