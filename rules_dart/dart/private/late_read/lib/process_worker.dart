/// The worker of a rule as the driver of `kept_state.dart` wants it: a process
/// that is asked over Bazel's protocol.
library;

import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'kept_state.dart';
import 'late_read.dart';

/// Runs a program of the rules as a worker with requests that a test makes up.
final class ProcessWorker implements KeptWorker {
  ProcessWorker._(this._replay, this._servedIn, this._pause, this._process);

  /// Starts the program of [action], with the [flags] beside those of the rule.
  ///
  /// [servedIn] finds in the timing line of a request how much of it came from
  /// what the worker keeps. The pause before the idle step is short, unless
  /// [realPause] says to wait as long as it takes without the driver.
  static Future<ProcessWorker> start(
    WorkerAction action, {
    required RegExp servedIn,
    List<String> flags = const [],
    Duration? realPause,
  }) async {
    final replay = Replay(action, flags: flags);
    return ProcessWorker._(
      replay,
      servedIn,
      realPause,
      await _start(replay, realPause),
    );
  }

  static Future<WorkerProcess> _start(Replay replay, Duration? realPause) =>
      WorkerProcess.start(
        replay,
        replay.flags,
        environment: {
          if (realPause == null) 'RULES_DART_WORKER_IDLE_MS': '250',
        },
      );

  final Replay _replay;
  final RegExp _servedIn;
  final Duration? _pause;
  WorkerProcess _process;

  /// The inputs in the execution root.
  Map<String, String> _saved = const {};

  @override
  int served = 0;

  @override
  Future<Answer> ask(Request request, {Request? seen}) async {
    _save(request.files, seen?.files ?? request.files);
    _process.log.clear();
    final Answer answer = await _answer(_process, request, seen ?? request);
    final String line = await _process.logged(': timing ');
    served = int.parse(_servedIn.firstMatch(line)?[1] ?? '0');
    return answer;
  }

  @override
  Future<Answer> fresh(Request request) async {
    _save(request.files, request.files);
    final WorkerProcess process = await WorkerProcess.start(_replay, const []);
    final Answer answer = await _answer(process, request, request);
    await process.close();
    return answer;
  }

  Future<Answer> _answer(
    WorkerProcess process,
    Request request,
    Request seen,
  ) => _replay.answer(
    process,
    request.arguments,
    {
      for (final MapEntry(key: path, value: text) in seen.files.entries)
        path: _digests[text] ??= Replay.digestOf(utf8.encode(text)),
    },
    {for (final path in request.outputs) path: false},
  );

  final Map<String, Uint8List> _digests = {};

  /// Puts [files] in place of the last ones. One that is not as [seen] was
  /// saved after Bazel sent the request, so its time says that, too: workers
  /// trust an output of an action that is older than the request.
  void _save(Map<String, String> files, Map<String, String> seen) {
    for (final String path in _saved.keys) {
      if (!files.containsKey(path)) {
        File('${_replay.root.path}/$path').deleteSync();
      }
    }
    files.forEach((path, text) {
      if (_saved[path] != text) _replay.write(path, text);
      if (seen[path] != text) {
        File('${_replay.root.path}/$path')
            .setLastModifiedSync(DateTime.now().add(const Duration(hours: 1)));
      }
    });
    _saved = files;
  }

  @override
  Future<void> idle() async {
    if (_pause case final Duration pause) {
      await Future<void>.delayed(pause);
    } else {
      await _process.logged('worker: idle step');
    }
  }

  @override
  Future<void> restart() async {
    await _process.close();
    _process = await _start(_replay, _pause);
  }

  @override
  Future<void> close() async {
    await _process.close();
    _replay.root.deleteSync(recursive: true);
  }
}
