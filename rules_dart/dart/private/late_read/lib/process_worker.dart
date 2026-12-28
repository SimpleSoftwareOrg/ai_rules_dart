/// The worker of a rule as the driver of `kept_state.dart` wants it: a process
/// that is asked over Bazel's protocol.
library;

import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart';

/// Runs a program of the rules as a worker with requests that a test makes up.
final class ProcessWorker implements KeptWorker {
  ProcessWorker._(
    this._replay,
    this._servedIn,
    this._pause,
    this._onTiming,
    this._inSandbox,
  );

  /// Starts the program of [action], with the [flags] beside those of the rule.
  ///
  /// [servedIn] finds in the timing line of a request how much of it came from
  /// what the worker keeps. The pause before the idle step is short, unless
  /// [realPause] says to wait as long as it takes without the driver.
  /// [onTiming] gets the timing line of each request to the kept worker.
  ///
  /// Outside of a sandbox, unless [inSandbox], no file is saved late and looks
  /// older than the request: Bazel ends a worker whose request it gives up.
  static Future<ProcessWorker> start(
    WorkerAction action, {
    required RegExp servedIn,
    List<String> flags = const [],
    Duration? realPause,
    void Function(String line)? onTiming,
    bool inSandbox = false,
  }) async {
    final replay = Replay(action, flags: flags, inSandbox: inSandbox);
    return ProcessWorker._(replay, servedIn, realPause, onTiming, inSandbox);
  }

  Future<WorkerProcess> _start() => WorkerProcess.start(
    _replay,
    _replay.flags,
    environment: {if (_pause == null) 'RULES_DART_WORKER_IDLE_MS': '250'},
  );

  final Replay _replay;
  final RegExp _servedIn;
  final Duration? _pause;
  final void Function(String line)? _onTiming;
  final bool _inSandbox;

  /// Null until its first request. A file that is late for that one may have
  /// been saved before the program was up.
  WorkerProcess? _process;

  /// The inputs in the execution root.
  Map<String, String> _saved = const {};

  @override
  int served = 0;

  @override
  Future<Answer> ask(Request request, {Request? seen, bool old = false}) async {
    final bool looksOld = old && _inSandbox;
    _save(request.files, seen?.files ?? request.files, looksOld: looksOld);
    // The time of a file's last change of any kind cannot be set.
    if (looksOld) await Future<void>.delayed(const Duration(milliseconds: 60));
    final WorkerProcess process = _process ??= await _start();
    process.log.clear();
    final Answer answer = await _answer(process, request, seen ?? request);
    final String line = await process.logged(': timing ');
    _onTiming?.call(line);
    served = _servedOf(line);
    return answer;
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

  Future<Answer> _answer(
    WorkerProcess process,
    Request request,
    Request seen,
  ) => _replay
      .answer(
        process,
        request.arguments,
        {
          for (final MapEntry(key: path, value: text) in seen.files.entries)
            path: _digestOf(path, text),
        },
        {for (final path in request.outputs) path: false},
      )
      .timeout(
        const Duration(minutes: 1),
        onTimeout: () =>
            throw StateError('a minute: ${process.log.join('\n')}'),
      );

  Uint8List _digestOf(String path, String text) {
    final (String, Uint8List)? last = _digests[path];
    if (last != null && last.$1 == text) return last.$2;
    final Uint8List digest = Replay.digestOf(utf8.encode(text));
    _digests[path] = (text, digest);
    return digest;
  }

  /// The last text of each file, and its digest.
  final Map<String, (String, Uint8List)> _digests = {};

  /// Puts [files] in place of the last ones. One that is not as [seen] was
  /// saved after Bazel sent the request, so its time says that, too: workers
  /// trust an output of an action that is older than the request. When it
  /// [looksOld], it was saved before the worker looked at the request.
  void _save(
    Map<String, String> files,
    Map<String, String> seen, {
    bool looksOld = false,
  }) {
    for (final String path in _saved.keys) {
      if (!files.containsKey(path)) {
        File('${_replay.root.path}/$path').deleteSync();
      }
    }
    files.forEach((path, text) {
      // Also one that is again as it was: Bazel saw another text in between.
      if (_saved[path] != text || seen[path] != text) {
        _replay.write(path, text);
      }
      if (seen[path] != text && !looksOld) {
        // A file's time, not an output's.
        // ignore: no_wall_clock_in_actions
        final DateTime later = DateTime.now().add(const Duration(hours: 1));
        File('${_replay.root.path}/$path').setLastModifiedSync(later);
      }
    });
    _saved = files;
  }

  @override
  Future<void> idle() async {
    if (_pause case final Duration pause) {
      await Future<void>.delayed(pause);
    } else {
      await _process!.logged('worker: idle step');
    }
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
