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

/// Serves what it kept for the inputs of the request before.
final class _OldDigests implements KeptWorker {
  _OldDigests(this._worker);

  final KeptWorker _worker;
  Request? _before;

  @override
  Future<Answer> ask(Request request, {Request? seen}) {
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
    );
  }

  @override
  Future<Answer> fresh(Request request) => _worker.fresh(request);

  @override
  int get served => _worker.served;

  @override
  Future<void> idle() => _worker.idle();

  @override
  Future<void> restart() => _worker.restart();

  @override
  Future<void> close() => _worker.close();
}

void main(List<String> arguments) {
  final WorkerAction action = WorkerAction.read(arguments.single)
      .singleWhere((action) => action.mnemonic == 'DartKernelLink');

  Future<void> run(
    int seed, {
    int steps = 80,
    List<String> flags = const [],
    Duration? realPause,
    KeptWorker Function(KeptWorker worker)? as,
  }) => sameAsFresh(
    start: () async {
      final KeptWorker worker = await ProcessWorker.start(
        action,
        servedIn: RegExp(r' hits=(\d+)'),
        flags: flags,
        realPause: realPause,
      );
      return as == null ? worker : as(worker);
    },
    edits: () => LinkEdits([seed]),
    seed: seed,
    steps: steps,
  );

  Matcher fails(String why) => throwsA(
    isA<KeptStateFailure>().having((e) => e.message, 'message', contains(why)),
  );

  if (_isNight) {
    final int seed = Random().nextInt(1 << 32);
    group('at night:', () {
      test('seed $seed', () => run(seed, steps: 1600));
      test('seed $seed, with room for few kernels', () {
        return run(seed, steps: 1600, flags: const ['--max-cache-mb=1']);
      });
      // Twelve of them, each longer than the 30 seconds that the worker waits.
      test('after real pauses', () {
        return run(9, realPause: const Duration(seconds: 40));
      });
    }, timeout: const Timeout(Duration(minutes: 25)));
    return;
  }

  // Each of these finds every fault that was planted: an index, base keys or a
  // kernel that is served without a look at its digest, or kept without a look
  // at whether it is what Bazel saw. Of 16 seeds, 5 do; base keys that are kept
  // are the hardest to find.
  for (final seed in const [6, 9, 11]) {
    test('seed $seed', () => run(seed));
  }

  test('digests of before the edit are found out', () {
    expect(run(9, as: _OldDigests.new), fails('a new process answers'));
  });

  test('a worker that keeps nothing proves nothing', () {
    expect(
      run(9, flags: const ['--max-cache-mb=0']),
      fails('what the worker keeps was never used'),
    );
  });
}
