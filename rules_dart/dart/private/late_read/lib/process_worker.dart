/// The worker of a rule as the driver of `kept_state.dart` wants it: a process
/// that is asked over Bazel's protocol.
library;

import 'dart:convert' show latin1;
import 'dart:io';
import 'dart:typed_data';

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart';
import 'package:rules_dart_worker/worker_protocol.dart'
    show workerClockOffsetFlag;

/// Runs a program of the rules as a worker with requests that a test makes up.
final class ProcessWorker implements KeptWorker {
  ProcessWorker._(
    this._replay,
    this._servedIn,
    this._onTiming,
    this._inSandbox,
    this._timingSubject,
    this._cancelRequest,
    this._includeStaticDigests,
  );

  /// Starts the program of [action], with the [flags] beside those of the rule.
  ///
  /// [servedIn] finds in the timing line of a request how much of it came from
  /// what the worker keeps.
  /// [onTiming] gets the timing line of each request to the kept worker.
  /// [timingSubject] returns the subject substring in `: timing <subject> ` to
  /// match when a cancelled request may emit its own line out of order.
  /// [cancelRequest] builds a variant of a request to cancel (for workers that
  /// run several requests at once and need distinct output paths).
  /// [includeStaticDigests] includes the digests of [action]'s non-source
  /// runfile inputs (such as SDK and tool files) in every request.
  ///
  /// Outside of a sandbox, unless [inSandbox], no file is saved late and looks
  /// older than the request: Bazel ends a worker whose request it gives up.
  static Future<ProcessWorker> start(
    WorkerAction action, {
    required RegExp servedIn,
    List<String> flags = const [],
    void Function(String line)? onTiming,
    bool inSandbox = false,
    String Function(Request request)? timingSubject,
    Request Function(Request request, int id)? cancelRequest,
    bool includeStaticDigests = false,
  }) async {
    final replay = Replay(action, flags: flags, inSandbox: inSandbox);
    return ProcessWorker._(
      replay,
      servedIn,
      onTiming,
      inSandbox,
      timingSubject,
      cancelRequest,
      includeStaticDigests,
    );
  }

  static const _clockOffsetMs = 10000;

  Future<WorkerProcess> _start() => WorkerProcess.start(
    _replay,
    [
      '$workerClockOffsetFlag$_clockOffsetMs',
      for (final flag in _replay.flags)
        flag.replaceFirst('{root}', _replay.root.path),
    ],
    environment: const {'RULES_DART_WORKER_IDLE_MS': '250'},
  );

  final Replay _replay;
  final RegExp _servedIn;
  final void Function(String line)? _onTiming;
  final bool _inSandbox;
  final String Function(Request request)? _timingSubject;
  final Request Function(Request request, int id)? _cancelRequest;
  final bool _includeStaticDigests;
  int _cancelCount = 0;

  /// The static digests of the action's runfile inputs, computed once.
  late final Map<String, Uint8List> _staticDigests = _replay.staticDigests();

  /// Null until its first request. A file that is late for that one may have
  /// been saved before the program was up.
  WorkerProcess? _process;

  /// The inputs in the execution root.
  Map<String, String> _saved = const {};

  @override
  int served = 0;

  @override
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  }) async {
    // On POSIX, looksOld covers the shifted worker clock and missing stat.changed
    // (Windows); worker_serve_test directly checks raw wallNow() vs sentAfter.
    // On POSIX, aged sets mtime only (stat.changed moves to now), so it triggers
    // isTimely == true outside a sandbox or on Windows.
    final bool looksOld = old && _inSandbox;
    _save(
      request.files,
      seen?.files ?? request.files,
      looksOld: looksOld,
      aged: aged,
    );
    final WorkerProcess process = _process ??= await _start();
    process.log.clear();
    final Answer answer = await _answer(process, request, seen ?? request);
    final String? subject = _timingSubject?.call(request);
    final String line = subject == null
        ? await process.logged(': timing ')
        : await process.loggedWhere(
            (l) => l.contains(': timing ') && l.contains(subject),
          );
    _onTiming?.call(line);
    served = _servedOf(line);
    return answer;
  }

  @override
  Future<void> cancel(Request request, {Request? seen}) async {
    final Request target = _cancelRequest == null
        ? request
        : _cancelRequest(request, ++_cancelCount);
    final Request effectiveSeen = seen == null
        ? target
        : (
            arguments: target.arguments,
            files: {...target.files, ...seen.files},
            outputs: target.outputs,
            unusedInputs: target.unusedInputs,
          );
    _save(target.files, effectiveSeen.files);
    // Only exempt outputs that do not belong to the caller's normal request,
    // so a caller without `cancelRequest` keeps undeclared-output checking.
    _replay.allowCancelledOutputs(
      target.outputs.keys.where((p) => !request.outputs.containsKey(p)),
    );
    final WorkerProcess process = _process ??= await _start();
    await process
        .requestCancelled(target.arguments, _inputDigests(effectiveSeen))
        .timeout(
          const Duration(minutes: 1),
          onTimeout: () =>
              throw StateError('a minute: ${process.log.join('\n')}'),
        );
  }

  @override
  Future<Answer> fresh(Request request) async {
    _save(request.files, request.files);
    final WorkerProcess process = await WorkerProcess.start(_replay, const []);
    try {
      final Answer answer = await _answer(process, request, request);
      served = _servedOf(await process.logged(': timing '));
      await process.close();
      return answer;
    } finally {
      await process.kill();
    }
  }

  int _servedOf(String line) =>
      int.parse(_servedIn.firstMatch(line)?[1] ?? '0');

  Map<String, Uint8List> _inputDigests(Request seen) => {
    if (_includeStaticDigests) ..._staticDigests,
    for (final MapEntry(key: path, value: text) in seen.files.entries)
      path: _digestOf(path, text),
  };

  Future<Answer> _answer(
    WorkerProcess process,
    Request request,
    Request seen,
  ) => _replay
      .answer(process, request.arguments, _inputDigests(seen), request.outputs)
      .timeout(
        const Duration(minutes: 1),
        onTimeout: () =>
            throw StateError('a minute: ${process.log.join('\n')}'),
      );

  Uint8List _digestOf(String path, String text) {
    final (String, Uint8List)? last = _digests[path];
    if (last != null && last.$1 == text) return last.$2;
    final Uint8List digest = Replay.digestOf(latin1.encode(text));
    _digests[path] = (text, digest);
    return digest;
  }

  /// The last text of each file, and its digest.
  final Map<String, (String, Uint8List)> _digests = {};

  static final DateTime _oldTime = DateTime.utc(2020, 1, 1, 0, 0, 0, 500);

  /// Puts [files] in place of the last ones. One that is not as [seen] was
  /// saved after Bazel sent the request, so its time says that, too: workers
  /// trust an output of an action that is older than the request. When it
  /// [looksOld], it was saved before the worker looked at the request.
  void _save(
    Map<String, String> files,
    Map<String, String> seen, {
    bool looksOld = false,
    bool aged = false,
  }) {
    for (final String path in _saved.keys) {
      if (!files.containsKey(path)) {
        File('${_replay.root.path}/$path').deleteSync();
      }
    }
    files.forEach((path, text) {
      // Also one that is again as it was: Bazel saw another text in between.
      if (_saved[path] != text || seen[path] != text) {
        _replay.write(path, text, encoding: latin1);
      }
      if (seen[path] != text && !looksOld) {
        // A file's time, not an output's.
        // ignore: no_wall_clock_in_actions
        final DateTime later = DateTime.now().add(const Duration(hours: 1));
        File('${_replay.root.path}/$path').setLastModifiedSync(later);
      } else if ((looksOld && seen[path] != text) ||
          (aged && path.startsWith('bazel-out/'))) {
        File('${_replay.root.path}/$path').setLastModifiedSync(_oldTime);
      } else if (path.startsWith('bazel-out/')) {
        // A file's time, not an output's.
        // ignore: no_wall_clock_in_actions
        final DateTime later = DateTime.now().add(const Duration(hours: 1));
        File('${_replay.root.path}/$path').setLastModifiedSync(later);
      }
    });
    _saved = files;
  }

  @override
  Future<void> idle() => _process!.logged('worker: idle step');

  @override
  Future<void> kill() async {
    await _process?.kill();
    _process = null;
  }

  @override
  Future<void> restart() async {
    await _process?.close();
    _process = null;
  }

  @override
  Future<void> close() async {
    await _process?.kill();
    _replay.root.deleteSync(recursive: true);
  }
}
