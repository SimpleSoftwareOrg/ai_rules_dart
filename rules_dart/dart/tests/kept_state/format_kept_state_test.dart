/// Compares a `DartFormat` worker over random series of edits with new
/// processes (see `//dart/private/late_read`).
library;

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart';
import 'package:late_read_driver/process_worker.dart';
import 'package:test/test.dart';

import 'format_edits.dart';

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

/// Replaces `Formatted N files (M changed) in X.XX seconds.` timing text.
final class _NormalizedWorker extends _Around {
  _NormalizedWorker(super._worker);

  static final RegExp _elapsed = RegExp(r'in [\d.]+ seconds');

  static Answer _strip(Answer answer) => (
    exitCode: answer.exitCode,
    log: answer.log.replaceAll(_elapsed, 'in <t> seconds'),
    outputs: answer.outputs,
  );

  @override
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  }) async =>
      _strip(await super.ask(request, seen: seen, old: old, aged: aged));

  @override
  Future<Answer> fresh(Request request) async =>
      _strip(await super.fresh(request));
}

void main(List<String> arguments) {
  final WorkerAction action = WorkerAction.read(arguments.single)
      .singleWhere((action) => action.mnemonic == 'DartFormat');
  final ({String dartPath, String sdkVersion, String languageVersion}) info =
      FormatEdits.fromAction(action.requestArguments);

  Future<void> run(
    int seed, {
    int steps = 110,
    int atLeast = 1,
    KeptWorker Function(KeptWorker worker)? as,
    bool inSandbox = false,
    bool cancels = true,
    bool dies = true,
  }) => sameAsFresh(
    start: () async {
      final KeptWorker raw = await ProcessWorker.start(
        action,
        servedIn: RegExp(r' remembered=(\d+)'),
        inSandbox: inSandbox,
        timingSubject: FormatEdits.stampOf,
        cancelRequest: FormatEdits.forCancel,
        includeStaticDigests: true,
      );
      final KeptWorker normalized = _NormalizedWorker(raw);
      return as == null ? normalized : as(normalized);
    },
    edits: () => FormatEdits(
      seed,
      dartPath: info.dartPath,
      sdkVersion: info.sdkVersion,
      defaultLanguageVersion: info.languageVersion,
    ),
    seed: seed,
    steps: steps,
    atLeast: atLeast,
    cancels: cancels,
    dies: dies,
    // A format check answers exit code 1 whenever any file needs formatting
    // or options warn, so half the steps may legitimately fail.
    maxFailPercent: 55,
    // Option/warning/late edits invalidate format memory; still require at
    // least 20% of changed steps to reuse remembered files.
    minServedPercent: 20,
    freshEdits: const {'missingInclude', 'languageVersion'},
  );

  Matcher fails(String why) => throwsA(
    isA<KeptStateFailure>().having((e) => e.message, 'message', contains(why)),
  );

  test('seed 7', () => run(7));
  test('seed 3', () => run(3));

  test('seed 2, in a sandbox', () => run(2, inSandbox: true));

  test(
    'an included ruleset saved between Bazel digest and read is not kept',
    () async {
      final KeptWorker worker = _NormalizedWorker(
        await ProcessWorker.start(
          action,
          servedIn: RegExp(r' remembered=(\d+)'),
          timingSubject: FormatEdits.stampOf,
          cancelRequest: FormatEdits.forCancel,
          includeStaticDigests: true,
        ),
      );
      addTearDown(worker.close);
      final Request base = FormatEdits(
        1,
        dartPath: info.dartPath,
        sdkVersion: info.sdkVersion,
        defaultLanguageVersion: info.languageVersion,
      ).now;
      const rules = 'dart/tests/kept_state/fmt/rules.yaml';
      const fileA = 'dart/tests/kept_state/fmt/lib/a.dart';
      const longLine = "final String text1 = 'value_1_xxxxxxxxxxxxxxxxxxxx';\n";
      final Request seen = (
        arguments: base.arguments,
        files: {
          ...base.files,
          fileA: longLine,
          rules: 'formatter:\n  page_width: 40\n',
        },
        outputs: base.outputs,
        unusedInputs: null,
      );
      final Request late = (
        arguments: base.arguments,
        files: {...seen.files, rules: 'formatter:\n  page_width: 80\n'},
        outputs: base.outputs,
        unusedInputs: null,
      );
      // Bazel saw page_width: 40; before reading, rules.yaml becomes 80.
      final Answer during = await worker.ask(late, seen: seen);
      expect(during.exitCode, 0, reason: during.log);

      // Put rules.yaml back to 40: worker must report Changed, not reuse clean.
      final Answer kept = await worker.ask(seen);
      final Answer fresh = await worker.fresh(seen);
      expect(kept.exitCode, fresh.exitCode, reason: kept.log);
      expect(kept.log, fresh.log);
      expect(kept.exitCode, 1);
    },
  );

  test('digests of before the edit are found out', () {
    expect(run(9, as: _OldDigests.new), fails('fails after these steps'));
  });

  test('a worker that forgets everything proves nothing', () {
    expect(
      run(9, as: _Forgets.new),
      fails('what the worker keeps was never used'),
    );
  });
}
