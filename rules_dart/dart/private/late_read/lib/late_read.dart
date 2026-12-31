/// Replays a worker action of the rules as Bazel would run it, with a file
/// that was saved after Bazel looked at it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:runfiles/runfiles.dart';

/// Three texts of one file that is saved while a build runs.
typedef Save = ({
  /// The file, from the execution root.
  String path,

  /// What the worker has seen before.
  String first,

  /// What Bazel sees, and what is put back.
  String right,

  /// What the worker reads in between.
  String late,
});

/// What a request answered, with the content of its outputs by path.
typedef Answer = ({int exitCode, String log, Map<String, String> outputs});

/// The worker action of one mnemonic, from the files of `worker_requests`.
final class WorkerAction {
  WorkerAction._(this._stem, this._row);

  /// The actions listed in the `requests.json` at [rlocation].
  static List<WorkerAction> read(String rlocation) {
    final list = File(_runfiles.rlocation(rlocation));
    final rows = json.decode(list.readAsStringSync()) as List<Object?>;
    return [
      for (final (int i, Object? row) in rows.indexed)
        WorkerAction._('${list.parent.path}/$i', row! as Map<String, Object?>),
    ];
  }

  static final Runfiles _runfiles = Runfiles.create();

  /// The runfiles of this test, which hold those of the programs too.
  static final String _treeRoot = Platform.environment['TEST_SRCDIR']!;

  final String _stem;
  final Map<String, Object?> _row;

  /// The mnemonic of the action.
  late final String mnemonic = _row['mnemonic']! as String;

  /// The arguments the rule passes: those of the worker, then the request.
  late final List<List<String>> _args = [
    for (var i = 0; i < (_row['args']! as int); i++)
      [
        for (final String line in File('$_stem.args$i').readAsLinesSync())
          if (line.length > 1 && line.startsWith("'") && line.endsWith("'"))
            line.substring(1, line.length - 1)
          else
            line,
      ],
  ];

  /// The request arguments that the rule passes.
  List<String> get requestArguments => _args.last;

  /// The outputs declared by the rule, by path and whether each is a folder.
  Map<String, bool> get outputs => _outputs;

  /// The input paths declared by the rule in the execution root.
  Iterable<String> get inputPaths => _inputs.keys;

  /// Each input's path in Bazel's execution root and in the runfiles.
  late final Map<String, String> _inputs = {
    for (final String line in File('$_stem.inputs').readAsLinesSync())
      if (line.split('\t') case [final path, final shortPath])
        path: path.endsWith('.runfiles')
            ? _treeRoot
            : _runfiles.rlocation(
                shortPath.startsWith('../')
                    ? shortPath.substring(3)
                    : '_main/$shortPath',
              ),
  };

  /// The inputs that a person edits: neither built nor of another repository.
  late final List<String> sources = [
    for (final path in _inputs.keys)
      if (!path.startsWith('bazel-out/') && !path.startsWith('external/')) path,
  ];

  late final Map<String, String> _env = (_row['env']! as Map<String, Object?>)
      .cast();

  late final Map<String, bool> _outputs = {
    for (final row in _row['outputs']! as List<Object?>)
      if (row case {
        'path': final String path,
        'directory': final bool directory,
      })
        path: directory,
  };
}

/// An execution root with the inputs of one [WorkerAction], and one worker
/// that serves all requests of [ask].
final class Replay {
  /// Lays out the inputs of [action]; the worker starts with the first [ask].
  ///
  /// The folder is named as those of Bazel's sandboxes, or without [inSandbox]
  /// as the one of all other workers: they look at that.
  Replay(
    this.action, {
    this.flags = const [],
    this.requestFlags = const [],
    this.json = false,
    bool inSandbox = true,
  }) : root = _newRoot(inSandbox: inSandbox) {
    action._inputs.forEach((path, runfile) {
      final to = '${root.path}/$path';
      if (action.sources.contains(path)) {
        write(path, File(runfile).readAsStringSync());
      } else if (FileSystemEntity.typeSync(runfile) ==
          FileSystemEntityType.notFound) {
        throw StateError('no runfile $runfile for the input $path');
      } else {
        _place(runfile, to);
      }
    });
  }

  /// Puts the input [from] at [to]: as a link, or on Windows, which makes links
  /// only for administrators, as a copy.
  static void _place(String from, String to) {
    Directory(to).parent.createSync(recursive: true);
    if (!Platform.isWindows) {
      Link(to).createSync(from);
    } else if (FileSystemEntity.isDirectorySync(from)) {
      for (final FileSystemEntity entry in Directory(from).listSync()) {
        _place(
          entry.path,
          '$to/${entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty)}',
        );
      }
    } else {
      File(from).copySync(to);
    }
  }

  /// The action that is replayed.
  final WorkerAction action;

  /// Startup flags beside those of the rule, for the worker of [ask]; `{root}`
  /// in one stands for [root].
  final List<String> flags;

  /// Arguments of each request beside those of the rule.
  final List<String> requestFlags;

  /// Whether the worker speaks JSON.
  final bool json;

  /// The execution root.
  final Directory root;

  static Directory _newRoot({required bool inSandbox}) {
    final Directory folder = Directory(Platform.environment['TEST_TMPDIR']!)
        .createTempSync();
    return inSandbox
        ? folder
        : (Directory('${folder.path}/execroot/_main')
            ..createSync(recursive: true));
  }

  final Map<String, Uint8List> _digests = {};
  late final Future<WorkerProcess> _kept = WorkerProcess.start(this, [
    for (final flag in flags) flag.replaceFirst('{root}', root.path),
  ]);

  /// The text of the file at [path] in [root].
  String read(String path) => File('${root.path}/$path').readAsStringSync();

  /// Saves [text] at [path] in [root].
  void write(String path, String text, {Encoding encoding = utf8}) =>
      File('${root.path}/$path')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text, encoding: encoding);

  /// The digest of each input file, as Bazel takes them before a request.
  Map<String, Uint8List> look() => {
    for (final path in action._inputs.keys)
      if (!path.endsWith('.runfiles'))
        for (final (String name, File file) in _filesAt(path))
          name: action.sources.contains(path)
              ? _digest(file)
              : _digests[name] ??= _digest(file),
  };

  /// The digests of the static inputs of [action] (those not in
  /// `action.sources`), cached across requests.
  Map<String, Uint8List> staticDigests() => {
    for (final path in action._inputs.keys)
      if (!path.endsWith('.runfiles') && !action.sources.contains(path))
        for (final (String name, File file) in _filesAt(path))
          name: _digests[name] ??= _digest(file),
  };

  /// Has the worker answer, told that its inputs are [seen].
  Future<Answer> ask([Map<String, Uint8List>? seen]) async =>
      await _answer(await _kept, seen ?? look());

  /// Has a new process answer.
  Future<Answer> askFresh() async {
    final WorkerProcess worker = await WorkerProcess.start(this, const []);
    final Answer answer = await _answer(worker, look());
    await worker.close();
    return answer;
  }

  /// Ends the worker and returns what it logged.
  Future<String> close() async {
    final String log = await (await _kept).close();
    root.deleteSync(recursive: true);
    return log;
  }

  Future<Answer> _answer(WorkerProcess worker, Map<String, Uint8List> seen) =>
      answer(
        worker,
        [...action._args.last, ...requestFlags],
        seen,
        action._outputs,
      );

  Map<String, bool> _lastOutputs = const {};
  final Set<String> _cancelledOutputs = {};

  /// Records [paths] as outputs belonging to cancelled requests that may
  /// still finish writing in the background on a multiplexed worker.
  void allowCancelledOutputs(Iterable<String> paths) =>
      _cancelledOutputs.addAll(paths);

  /// Has [worker] answer a request with these [arguments], told that its inputs
  /// are [seen]. The [outputs], by path, are folders where they say so.
  Future<Answer> answer(
    WorkerProcess worker,
    List<String> arguments,
    Map<String, Uint8List> seen,
    Map<String, bool> outputs,
  ) async {
    // Also those of the request before, so that a late write to them shows.
    final Map<String, bool> gone = {..._lastOutputs, ...outputs};
    _lastOutputs = outputs;
    gone.forEach((path, isDirectory) {
      final to = '${root.path}/$path';
      if (isDirectory) {
        final directory = Directory(to);
        if (directory.existsSync()) directory.deleteSync(recursive: true);
        directory.createSync(recursive: true);
      } else {
        final file = File(to);
        if (file.existsSync()) file.deleteSync();
        file.parent.createSync(recursive: true);
      }
    });
    final Set<String> before = _files();
    final (int exitCode, String log) = await worker.request(arguments, seen);
    for (final String path in _files().difference(before)) {
      final Iterable<String> named = outputs.keys
          .followedBy(_ownFolders)
          .followedBy(_cancelledOutputs);
      if (named.every((e) => path != e && !path.startsWith('$e/'))) {
        throw StateError('$path is written, but the request does not name it');
      }
    }
    outputs.forEach((path, isDirectory) {
      if (!isDirectory && Directory('${root.path}/$path').existsSync()) {
        // Nothing would empty it before the next request.
        throw StateError('$path is a folder, not a file as the request says');
      }
    });
    return (
      exitCode: exitCode,
      log: log,
      outputs: {
        for (final path in outputs.keys)
          for (final (String name, File file) in _filesAt(path))
            name: latin1.decode(file.readAsBytesSync()),
      },
    );
  }

  /// The folders in [root] that a flag gives the worker to write to.
  late final List<String> _ownFolders = [
    for (final flag in flags)
      if (flag.split('{root}/') case [_, final folder]) folder,
  ];

  /// The paths in [root], without what links lead to.
  Set<String> _files() {
    final found = <String>{};
    void walk(Directory dir) {
      final List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on PathNotFoundException {
        // A cancelled request on a multiplexed worker may remove its temp
        // layout directory while this walk runs.
        return;
      }
      for (final entry in entries) {
        final String rel = entry.path
            .substring(root.path.length + 1)
            .replaceAll(r'\', '/');
        if (_cancelledOutputs.any((c) => rel == c || rel.startsWith('$c/'))) {
          continue;
        }
        if (entry is Directory) {
          walk(entry);
        } else {
          found.add(rel);
        }
      }
    }

    walk(root);
    return found;
  }

  Iterable<(String, File)> _filesAt(String path) sync* {
    final at = '${root.path}/$path';
    if (FileSystemEntity.isDirectorySync(at)) {
      for (final FileSystemEntity entry in Directory(
        at,
      ).listSync(recursive: true)) {
        if (entry is File) {
          yield (
            entry.path.substring(root.path.length + 1).replaceAll(r'\', '/'),
            entry,
          );
        }
      }
    } else if (File(at).existsSync()) {
      yield (path, File(at));
    }
  }

  /// SHA-256 as 64 hex digits, which is what Bazel sends; in JSON, where this is
  /// a field of bytes, as the base64 of these.
  static Uint8List _digest(File file) => digestOf(file.readAsBytesSync());

  /// The digest that Bazel sends for a file with these [bytes].
  static Uint8List digestOf(Uint8List bytes) => utf8.encode(
    [for (final byte in sha256Of(bytes)) byte.toRadixString(16).padLeft(2, '0')]
        .join(),
  );
}

/// A program of the rules that runs as a worker.
final class WorkerProcess {
  WorkerProcess._(this._process, this._json);

  /// Starts the program of [replay] with [flags] beside those of the rule, and
  /// [environment] beside its own.
  static Future<WorkerProcess> start(
    Replay replay,
    List<String> flags, {
    Map<String, String> environment = const {},
  }) async {
    final [String executable, ...List<String> arguments] = [
      for (final part in replay.action._args.take(
        replay.action._args.length - 1,
      ))
        ...part,
    ];
    final String? tempDir = Platform.environment['TEST_TMPDIR'];
    return WorkerProcess._(
      await Process.start(
        '${replay.root.path}/$executable',
        [...arguments, '--persistent_worker', ...flags],
        workingDirectory: replay.root.path,
        environment: {
          if (tempDir != null && tempDir.isNotEmpty) ...{
            'TMP': tempDir,
            'TEMP': tempDir,
            'TMPDIR': tempDir,
          },
          ...replay.action._env,
          'RULES_DART_WORKER_TIMING': '1',
          ...environment,
        },
        includeParentEnvironment: false,
      ),
      replay.json,
    );
  }

  final Process _process;
  final bool _json;

  /// The lines that the worker logged so far.
  final List<String> log = [];
  late final Future<void> _logEnds = _process.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .forEach((line) {
        log.add(line);
        _logGrows.add(null);
      });
  final StreamController<void> _logGrows = StreamController.broadcast();
  final Map<int, Completer<(int, String, bool)>> _pending = {};
  int _nextRequestId = 1;
  bool _reading = false;
  (Object, StackTrace)? _streamError;

  void _ensureReading() {
    if (_reading) return;
    _reading = true;
    final Stream<(int, String, int, bool)> stream = _json
        ? _process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .map(_readJson)
        : WorkerFrames(_process.stdout).map(_readProto);
    stream.listen(
      (response) {
        final (exitCode, output, requestId, wasCancelled) = response;
        _pending.remove(requestId)?.complete((exitCode, output, wasCancelled));
      },
      onError: (Object error, StackTrace stack) {
        _streamError = (error, stack);
        final List<Completer<(int, String, bool)>> waiters = _pending.values
            .toList();
        _pending.clear();
        for (final waiter in waiters) {
          waiter.completeError(error, stack);
        }
      },
      onDone: () async {
        await _logEnds;
        final int code = await _process.exitCode;
        final error = StateError(
          'the worker ended with $code: ${log.join('\n')}',
        );
        final StackTrace stack = StackTrace.current;
        _streamError = (error, stack);
        final List<Completer<(int, String, bool)>> waiters = _pending.values
            .toList();
        _pending.clear();
        for (final waiter in waiters) {
          waiter.completeError(error, stack);
        }
      },
    );
  }

  /// The first line of [log] with [text], once there is one.
  Future<String> logged(String text) =>
      loggedWhere((line) => line.contains(text));

  /// The first line of [log] matching [test], once there is one.
  Future<String> loggedWhere(bool Function(String line) test) async {
    while (true) {
      for (final String line in log.toList()) {
        if (test(line)) return line;
      }
      await _logGrows.stream.first.timeout(const Duration(minutes: 1));
    }
  }

  /// The exit code and the messages for a request with these [arguments], told
  /// that the digests of the inputs are [inputs].
  Future<(int, String)> request(
    List<String> arguments,
    Map<String, Uint8List> inputs,
  ) async {
    final (int exitCode, String output, _) = await _send(
      0,
      arguments,
      inputs,
      cancelAfterSend: false,
    );
    return (exitCode, output);
  }

  /// Sends a request with these [arguments] and [inputs], immediately followed
  /// by a cancel frame for the same request id. Returns whether the worker
  /// answered it as cancelled (or completed it before the cancel arrived).
  Future<({int exitCode, String output, bool wasCancelled})> requestCancelled(
    List<String> arguments,
    Map<String, Uint8List> inputs,
  ) async {
    final int id = _nextRequestId++;
    final (int exitCode, String output, bool wasCancelled) = await _send(
      id,
      arguments,
      inputs,
      cancelAfterSend: true,
    );
    return (exitCode: exitCode, output: output, wasCancelled: wasCancelled);
  }

  Future<(int, String, bool)> _send(
    int requestId,
    List<String> arguments,
    Map<String, Uint8List> inputs, {
    required bool cancelAfterSend,
  }) async {
    unawaited(_logEnds);
    _ensureReading();
    if (_streamError case (final Object error, final StackTrace stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    final completer = Completer<(int, String, bool)>();
    _pending[requestId] = completer;
    if (_json) {
      _process.stdin.writeln(
        json.encode({
          'arguments': arguments,
          'inputs': [
            for (final MapEntry(key: path, value: digest) in inputs.entries)
              {'path': path, 'digest': base64.encode(digest)},
          ],
          if (requestId != 0) 'requestId': requestId,
        }),
      );
      if (cancelAfterSend) {
        _process.stdin.writeln(
          json.encode({'requestId': requestId, 'cancel': true}),
        );
      }
    } else {
      final Uint8List request = _message([
        for (final argument in arguments) (1, utf8.encode(argument)),
        for (final MapEntry(key: path, value: digest) in inputs.entries)
          (2, _message([(1, utf8.encode(path)), (2, digest)])),
      ], requestId: requestId);
      _process.stdin.add(
        (WorkerWriter()
              ..varint(request.length)
              ..raw(request))
            .takeBytes(),
      );
      if (cancelAfterSend) {
        final Uint8List cancel = _message(
          const [],
          requestId: requestId,
          cancel: true,
        );
        _process.stdin.add(
          (WorkerWriter()
                ..varint(cancel.length)
                ..raw(cancel))
              .takeBytes(),
        );
      }
    }
    await _process.stdin.flush();
    return await completer.future;
  }

  /// Ends the worker and returns what it logged.
  Future<String> close() async {
    await _process.stdin.close();
    final int code = await _process.exitCode;
    if (code != 0) throw StateError('the worker ended with $code');
    await _logEnds;
    return log.map((line) => '$line\n').join();
  }

  /// Ends the worker, whatever it does.
  Future<void> kill() async {
    _process.kill(ProcessSignal.sigkill);
    await _process.exitCode;
  }

  static (int, String, int, bool) _readJson(String line) =>
      switch (json.decode(line)) {
        {'exitCode': final int code, 'output': final String output} &&
            final Map<String, Object?> map =>
          (
            code,
            output,
            switch (map['requestId']) {
              final int id => id,
              _ => 0,
            },
            map['wasCancelled'] == true,
          ),
        final Object? other => throw FormatException('no response: $other'),
      };

  static (int, String, int, bool) _readProto(Uint8List frame) =>
      _readFields(WorkerReader(frame));

  static (int, String, int, bool) _readFields(WorkerReader reader) {
    var exitCode = 0;
    var output = '';
    var requestId = 0;
    var wasCancelled = false;
    while (!reader.isDone) {
      final int tag = reader.varint();
      switch (tag >> 3) {
        case 1:
          exitCode = reader.varint();
        case 2:
          output = reader.string();
        case 3:
          requestId = reader.varint();
        case 4:
          wasCancelled = reader.varint() != 0;
        default:
          reader.skip(tag & 7);
      }
    }
    return (exitCode, output, requestId, wasCancelled);
  }

  /// A protobuf message of length-delimited [fields], with optional
  /// `request_id` (field 3) and `cancel` (field 4) varints.
  static Uint8List _message(
    List<(int, List<int>)> fields, {
    int requestId = 0,
    bool cancel = false,
  }) {
    final WorkerWriter writer = fields.fold(
      WorkerWriter(),
      (writer, field) => writer
        ..varint((field.$1 << 3) | 2)
        ..varint(field.$2.length)
        ..raw(field.$2),
    );
    if (requestId != 0) {
      writer
        ..varint((3 << 3) | 0)
        ..varint(requestId);
    }
    if (cancel) {
      writer
        ..varint((4 << 3) | 0)
        ..varint(1);
    }
    return writer.takeBytes();
  }
}
