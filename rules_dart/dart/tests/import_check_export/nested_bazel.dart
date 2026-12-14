import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// How long the JVM gets to write its thread dump, and killed processes to
/// close their output.
const _grace = Duration(seconds: 3);

/// How long a killed server gets to end.
const _killWait = Duration(seconds: 15);

/// [limit], or what is left until [end] if that is less.
///
/// Throws a [StateError] if too little is left to run a command at all.
Duration limitBefore(
  Duration end,
  Duration limit, {
  required Duration elapsed,
}) {
  final Duration left = end - elapsed;
  if (left < const Duration(seconds: 10)) {
    throw StateError(
      'No time left for a nested Bazel command: '
      'the ones before it took ${elapsed.inSeconds} s.',
    );
  }
  return left < limit ? left : limit;
}

/// Flags that make the Bazel server write thread dumps of itself while a
/// command runs under [limit]: two of them before the limit passes.
///
/// They are the only source of a thread dump on Windows. The server has no
/// console there, so Ctrl+Break does not reach it, and Bazel's embedded JDK
/// has no `jstack` on any platform.
List<String> threadDumpFlags(Duration limit) => [
  '--experimental_enable_thread_dump',
  '--experimental_thread_dump_interval=${limit.inSeconds * 2 ~/ 5}s',
];

/// A nested Bazel command that did not end within its limit.
final class NestedBazelHang implements Exception {
  /// A hang described by [report].
  NestedBazelHang(this.report);

  /// The command, its output and what the server was doing.
  final String report;

  @override
  String toString() => report;
}

/// Runs a nested Bazel client and kills it, its server and everything they
/// started if it takes longer than [limit].
///
/// The command has ended when the client has exited and its output is closed.
/// Throws a [NestedBazelHang] with the command, the output up to then, the
/// thread dumps of the server in [outputBase] and the end of its `java.log`.
///
/// The server's own dump ([threadDumpFlags]) exists only while the server runs
/// a command. A server that hangs before or after one is dumped by SIGQUIT on
/// Linux and macOS, and not at all on Windows.
Future<ProcessResult> runNestedBazel(
  String executable,
  List<String> args, {
  required String outputBase,
  required Duration limit,
  String? workingDirectory,
  Map<String, String>? environment,
  bool runInShell = false,
}) async {
  final Process client = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: environment == null,
    runInShell: runInShell,
  );
  unawaited(client.stdin.close());
  int? exitCode;
  final out = _Output(client.stdout);
  final err = _Output(client.stderr);
  final Future<void> ended = Future.wait<void>([
    client.exitCode.then((code) => exitCode = code),
    out.closed,
    err.closed,
  ]).then((_) {});
  try {
    await ended.timeout(limit);
    return ProcessResult(client.pid, exitCode!, '$out', '$err');
  } on TimeoutException {
    final state = exitCode == null
        ? 'the client was still running'
        : 'the client had exited with $exitCode, but its output was still open';
    final pidFile = File(p.join(outputBase, 'server', 'server.pid.txt'));
    final int? server = int.tryParse(_read(pidFile).trim());
    if (server != null && !Platform.isWindows) {
      // The JVM answers with a thread dump in `jvm.out`.
      Process.killPid(server, ProcessSignal.sigquit);
      await Future<void>.delayed(_grace);
    }
    await _killTrees([if (exitCode == null) client.pid, ?server]);
    // A killed server takes a moment to end, and on Windows keeps its files
    // open until then.
    final waited = Stopwatch()..start();
    var serverRuns = server != null;
    while (serverRuns && waited.elapsed < _killWait) {
      serverRuns = await isRunning(server!);
    }
    // On Linux, the next client takes a killed server that is not reaped yet
    // for a running one, and fails if it is reaped before the client kills it.
    // Without this file the client looks for no server to kill.
    String? pidFileLeft;
    if (server != null && !serverRuns) {
      try {
        pidFile.deleteSync();
      } on FileSystemException catch (e) {
        pidFileLeft = '$e';
      }
    }
    // A process this did not find may hold the output open for ever.
    await ended.timeout(_grace, onTimeout: () {});
    await out.cancel();
    await err.cancel();
    throw NestedBazelHang(
      [
        'Nested Bazel command not done after ${limit.inSeconds} s: $state.',
        'Killed the client and the server (pid ${server ?? 'unknown'}).',
        if (serverRuns) 'The server still runs.',
        ?pidFileLeft,
        'command: $executable ${args.join(' ')}',
        'directory: ${workingDirectory ?? Directory.current.path}',
        '--- stdout\n$out',
        '--- stderr\n$err',
        ..._serverState(outputBase),
      ].join('\n'),
    );
  }
}

/// One output stream of a process, readable before it is closed.
final class _Output {
  _Output(Stream<List<int>> stream) {
    _subscription = stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(_text.write, onDone: _closed.complete);
  }

  final _text = StringBuffer();
  final _closed = Completer<void>();
  late final StreamSubscription<String> _subscription;

  Future<void> get closed => _closed.future;

  Future<void> cancel() => _subscription.cancel();

  @override
  String toString() => '$_text';
}

/// What the server in [outputBase] left behind about itself.
List<String> _serverState(String outputBase) {
  final File? dump = _last(
    p.join(outputBase, 'server', 'thread_dumps'),
    'thread_dump.',
  );
  // The log itself: the `java.log` link to it is not there on every platform.
  final File? log = _last(outputBase, 'java.log.');
  final List<String> logLines = log == null
      ? const ['none']
      : const LineSplitter().convert(_read(log));
  return [
    '--- thread dump by the server: ${dump?.path ?? 'none, it was not running a command'}',
    if (dump != null) _read(dump),
    '--- jvm.out (on Linux and macOS with the thread dump by SIGQUIT)',
    _read(File(p.join(outputBase, 'server', 'jvm.out'))),
    '--- end of java.log',
    ...logLines.skip(logLines.length > 100 ? logLines.length - 100 : 0),
  ];
}

/// The last written file in [directory] whose name starts with [prefix].
File? _last(String directory, String prefix) {
  final dir = Directory(directory);
  if (!dir.existsSync()) return null;
  final List<File> files = [
    for (final File file in dir.listSync().whereType<File>())
      if (p.basename(file.path).startsWith(prefix)) file,
  ]..sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
  return files.lastOrNull;
}

String _read(File file) {
  try {
    return utf8.decode(file.readAsBytesSync(), allowMalformed: true);
  } on FileSystemException catch (e) {
    return 'cannot read ${file.path}: ${e.osError?.message ?? e.message}';
  }
}

/// Kills the processes [roots] and all their descendants.
Future<void> _killTrees(List<int> roots) async {
  if (Platform.isWindows) {
    for (final pid in roots) {
      await Process.run('taskkill', ['/F', '/T', '/PID', '$pid']);
    }
    return;
  }
  final children = <int, List<int>>{};
  for (final String line in const LineSplitter().convert(
    await _ps(['-A', '-o', 'pid=', '-o', 'ppid=']),
  )) {
    final [int pid, int parent] = [
      for (final field in line.trim().split(RegExp(r'\s+'))) int.parse(field),
    ];
    (children[parent] ??= []).add(pid);
  }
  final all = [...roots];
  for (var i = 0; i < all.length; i++) {
    all.addAll(children[all[i]] ?? const []);
  }
  for (final pid in all) {
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}

/// Whether the process [pid] runs, a killed one that is not reaped yet aside.
Future<bool> isRunning(int pid) async {
  if (Platform.isWindows) {
    final ProcessResult tasks = await Process.run('tasklist', [
      '/FI',
      'PID eq $pid',
      '/NH',
    ]);
    return '${tasks.stdout}'.contains(' $pid ');
  }
  final String state = (await _ps(['-o', 'stat=', '-p', '$pid'])).trim();
  return state.isNotEmpty && !state.startsWith('Z');
}

/// The output of `ps`, empty where there is none, as in a slim container: a
/// hang is then still reported, but only the client and the server are killed.
Future<String> _ps(List<String> args) async {
  try {
    return '${(await Process.run('ps', args)).stdout}';
  } on ProcessException {
    return '';
  }
}
