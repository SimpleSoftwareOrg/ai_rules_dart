/// Compares `DartAnalyzerSummary` and `DartAnalyze` workers over random series
/// of edits and late dependency summaries with new processes (see
/// `//dart/private/late_read`).
library;

import 'dart:convert' show json;
import 'dart:io' show Platform;

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart';
import 'package:late_read_driver/process_worker.dart';
import 'package:test/test.dart';

import 'analyzer_edits.dart';

const _workerFlags = [
  '--analysis-session-min-files=1',
  '--analysis-store-min-inputs=0',
  '--analysis-cache-dir={root}/store',
];

final RegExp _reusePattern = RegExp(
  r'\b(?:session=(?:hit|swapped)|replay=hit|(?:hits|reused)=[1-9]\d*)',
);

/// A worker with a fault or adapter around it.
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

/// Forgets everything (including the disk store) before each request.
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

/// Tracks analyzer reuse from timing lines (`session=hit`, `replay=hit`,
/// `hits>0`, `reused>0`) and replaces virtual `an_dep_src/*` entries with real
/// `dep.sum` / `dep.digest` outputs under `bazel-out/cfg/`.
final class _WithDepSummary extends _Around {
  _WithDepSummary(
    super._worker, {
    required this.summarizeAction,
    required this.mode,
    required this.sdkPath,
    required this.sdkSummaryPath,
    required this.reused,
  });

  final WorkerAction summarizeAction;
  final AnalyzerMode mode;
  final String sdkPath;
  final String sdkSummaryPath;
  final bool Function() reused;
  final Map<String, Map<String, String>> _summaryCache = {};
  ProcessWorker? _builder;
  int _lastServed = 0;

  @override
  int get served => _lastServed;

  Future<ProcessWorker> _getBuilder() async =>
      _builder ??= await ProcessWorker.start(
        summarizeAction,
        servedIn: RegExp(r' hits=(\d+)'),
        flags: const ['--analysis-cache-mb=0'],
        includeStaticDigests: true,
      );

  Future<Map<String, String>> _buildDep(
    String languageVersion,
    Map<String, String> sources,
  ) async {
    final String key = json.encode({
      'lang': languageVersion,
      'src': Map.fromEntries(
        sources.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
      ),
    });
    if (_summaryCache[key] case final cached?) return cached;
    final Request req = AnalyzerEdits.buildDepSummaryRequest(
      mode: mode,
      sdkPath: sdkPath,
      sdkSummaryPath: sdkSummaryPath,
      languageVersion: languageVersion,
      sources: sources,
    );
    final Answer answer = await (await _getBuilder()).ask(req);
    if (answer.exitCode != 0) {
      throw StateError('failed to summarize dep: ${answer.log}');
    }
    final String sumPath = AnalyzerEdits.depSumPath(mode);
    final String digestPath = AnalyzerEdits.depDigestPath(mode);
    final Map<String, String> built = {
      sumPath: answer.outputs[sumPath]!,
      digestPath: answer.outputs[digestPath]!,
    };
    _summaryCache[key] = built;
    return built;
  }

  Future<Request> _materialize(Request request) async {
    if (!request.files.keys.any((k) => k.startsWith(depSourcePrefix))) {
      return request;
    }
    final files = <String, String>{};
    var lang = '3.11';
    final depSrc = <String, String>{};
    for (final MapEntry(:key, :value) in request.files.entries) {
      if (!key.startsWith(depSourcePrefix)) {
        files[key] = value;
      } else if (key == '${depSourcePrefix}lang') {
        lang = value;
      } else if (key.startsWith('${depSourcePrefix}lib/')) {
        depSrc[key.substring('${depSourcePrefix}lib/'.length)] = value;
      }
    }
    files.addAll(await _buildDep(lang, depSrc));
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
    final Answer answer = await super.ask(
      mat,
      seen: matSeen,
      old: old,
      aged: aged,
    );
    _lastServed = reused() ? 1 : 0;
    return answer;
  }

  @override
  Future<Answer> fresh(Request request) async {
    final Answer answer = await super.fresh(await _materialize(request));
    _lastServed = 0;
    return answer;
  }

  @override
  Future<void> close() async {
    await _builder?.close();
    await super.close();
  }
}

void main(List<String> arguments) {
  final List<WorkerAction> actions = WorkerAction.read(arguments.single);
  final WorkerAction summarizeAction = actions.singleWhere(
    (action) => action.mnemonic == 'DartAnalyzerSummary',
  );
  final WorkerAction analyzeAction = actions.singleWhere(
    (action) => action.mnemonic == 'DartAnalyze',
  );
  final String sdkVersion = Platform.version.split(' ').first;

  void defineGroup(AnalyzerMode mode, WorkerAction action) {
    final ({String sdkPath, String sdkSummaryPath}) info =
        AnalyzerEdits.fromAction(action.requestArguments);

    Future<void> run(
      int seed, {
      int steps = 60,
      int atLeast = 1,
      List<String> flags = _workerFlags,
      bool stores = true,
      KeptWorker Function(KeptWorker worker)? as,
      bool inSandbox = false,
      bool dropsOnLate = true,
      int minServedPercent = 25,
    }) => sameAsFresh(
      start: () async {
        var lastLine = '';
        final KeptWorker raw = await ProcessWorker.start(
          action,
          servedIn: RegExp(r' hits=(\d+)'),
          flags: flags,
          onTiming: (line) => lastLine = line,
          inSandbox: inSandbox,
          includeStaticDigests: true,
        );
        final KeptWorker worker = _WithDepSummary(
          raw,
          summarizeAction: summarizeAction,
          mode: mode,
          sdkPath: info.sdkPath,
          sdkSummaryPath: info.sdkSummaryPath,
          reused: () => _reusePattern.hasMatch(lastLine),
        );
        return as == null ? worker : as(worker);
      },
      edits: () => AnalyzerEdits(
        seed,
        mode: mode,
        sdkPath: info.sdkPath,
        sdkSummaryPath: info.sdkSummaryPath,
        sdkVersion: sdkVersion,
      ),
      seed: seed,
      steps: steps,
      atLeast: atLeast,
      // Allow disk-store reuse across restart/die when `--analysis-cache-dir`
      // is given.
      stores: stores,
      dies: true,
      allowUnused: true,
      dropsOnLate: dropsOnLate,
      minServedPercent: minServedPercent,
      maxFailPercent: 40,
      freshEdits: const {'depOutline', 'depConst', 'depRename', 'langVersion'},
    );

    Matcher fails(String why) => throwsA(
      isA<KeptStateFailure>().having(
        (e) => e.message,
        'message',
        contains(why),
      ),
    );

    group(mode.name, () {
      test('seed 5', () => run(5));
      test('seed 13, in a sandbox', () => run(13, inSandbox: true));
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
          run(
            9,
            as: _Forgets.new,
            stores: false,
            flags: const [
              '--analysis-session-min-files=1',
              '--analysis-store-min-inputs=0',
            ],
          ),
          fails('what the worker keeps was never used'),
        );
      });
    });
  }

  defineGroup(AnalyzerMode.summarize, summarizeAction);
  defineGroup(AnalyzerMode.analyze, analyzeAction);
}
