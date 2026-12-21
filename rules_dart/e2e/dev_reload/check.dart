/// Drives `@rules_dart//dart:dev` through a hot reload session against the
/// local `//:server` binary.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const Duration _startTimeout = Duration(seconds: 180);
const Duration _reloadTimeout = Duration(seconds: 120);
const Duration _restartTimeout = Duration(seconds: 120);
const Duration _requestTimeout = Duration(seconds: 10);
const Duration _syntaxErrorWait = Duration(seconds: 20);
const Duration _quitTimeout = Duration(seconds: 60);
const Duration _pollInterval = Duration(milliseconds: 200);

Future<void> main() async {
  final String? workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  if (workspace == null || workspace.isEmpty) {
    stderr.writeln('dev_reload: BUILD_WORKSPACE_DIRECTORY is unset');
    exit(2);
  }
  final server = File('$workspace/server.dart');
  if (!server.existsSync()) {
    stderr.writeln('dev_reload: no server.dart in $workspace');
    exit(2);
  }
  final String original = server.readAsStringSync();
  final String bazel = Platform.environment['BAZEL'] ?? 'bazel';
  final int port = await _freePort();
  _Tool? tool;
  StreamSubscription<String>? outSub;
  StreamSubscription<String>? errSub;
  var failed = false;
  try {
    _step(1, 'start the dev loop on port $port and serve v1');
    final Process process = await Process.start(
      bazel,
      <String>[
        'run',
        '@rules_dart//dart:dev',
        '--',
        'run',
        '--bazel-target=//:server',
        '--',
        '$port',
      ],
      workingDirectory: workspace,
      environment: _childEnvironment(),
      includeParentEnvironment: false,
    );
    final dev = _Tool(process);
    tool = dev;
    outSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stdout.write);
    errSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stderr.write);
    await _waitForBody(
      port,
      (String body) => body == 'v1',
      timeout: _startTimeout,
      description: 'v1 on startup',
      tool: dev,
    );
    final int pid = await _waitForPid(
      port,
      timeout: _startTimeout,
      description: 'the server PID',
      tool: dev,
    );

    _step(2, 'rewrite msg() to v2, send r, and expect v2 from the same PID');
    server.writeAsStringSync(_withMsg(original, 'v2'));
    await _sendKey(dev.process, 'r');
    await _waitForBody(
      port,
      (String body) => body == 'v2',
      timeout: _reloadTimeout,
      description: 'v2 after r',
      tool: dev,
    );
    final int reloadedPid = await _waitForPid(
      port,
      timeout: _reloadTimeout,
      description: 'the PID after r',
      tool: dev,
    );
    if (reloadedPid != pid) {
      throw StateError(
        'r changed the PID from $pid to $reloadedPid; hot reload must keep '
        'the running process',
      );
    }

    _step(
      3,
      'append a syntax error, send r, and expect v2 to keep serving after '
      '20 s',
    );
    server.writeAsStringSync('${_withMsg(original, 'v2')}\nvoid broken( {\n');
    await _sendKey(dev.process, 'r');
    await Future<void>.delayed(_syntaxErrorWait);
    if (dev.exited) {
      throw StateError(
        'the dev tool exited with code ${dev.exitCode} after a failed build; '
        'the running program should keep serving',
      );
    }
    await _expectBody(port, 'v2', description: 'v2 after a failed build');
    final int pidAfterFailedBuild = await _expectPid(port);
    if (pidAfterFailedBuild != pid) {
      throw StateError(
        'a failed build changed the PID from $pid to $pidAfterFailedBuild',
      );
    }

    _step(4, 'fix msg() to v3, send r, and expect v3 from the same PID');
    server.writeAsStringSync(_withMsg(original, 'v3'));
    await _sendKey(dev.process, 'r');
    await _waitForBody(
      port,
      (String body) => body == 'v3',
      timeout: _reloadTimeout,
      description: 'v3 after r',
      tool: dev,
    );
    final int fixedPid = await _waitForPid(
      port,
      timeout: _reloadTimeout,
      description: 'the PID after the fixed reload',
      tool: dev,
    );
    if (fixedPid != pid) {
      throw StateError(
        'reloading the fix changed the PID from $pid to $fixedPid',
      );
    }

    _step(5, 'send R and expect v3 from a different PID');
    await _sendKey(dev.process, 'R');
    final int restartedPid = await _waitForPid(
      port,
      notEqualTo: pid,
      timeout: _restartTimeout,
      description: 'a new PID after R',
      tool: dev,
    );
    await _waitForBody(
      port,
      (String body) => body == 'v3',
      timeout: _restartTimeout,
      description: 'v3 after R',
      tool: dev,
    );
    if (restartedPid == pid) {
      throw StateError('R kept the PID $pid instead of starting a new process');
    }

    _step(6, 'send q and expect the tool to exit and the port to close');
    await _sendKey(dev.process, 'q');
    final int exitCode;
    try {
      exitCode = await dev.process.exitCode.timeout(_quitTimeout);
    } on TimeoutException {
      throw StateError(
        'the dev tool did not exit within ${_quitTimeout.inSeconds} s of q',
      );
    }
    dev.exited = true;
    dev.exitCode = exitCode;
    if (exitCode != 0) {
      throw StateError('the dev tool exited with code $exitCode after q');
    }
    await _expectPortRefused(port);
    stdout.writeln('dev_reload: all 6 steps passed');
  } on Object catch (error, stackTrace) {
    failed = true;
    stderr.writeln('dev_reload: FAILED: $error');
    stderr.writeln(stackTrace);
  } finally {
    try {
      server.writeAsStringSync(original);
    } on FileSystemException catch (e) {
      failed = true;
      stderr.writeln('dev_reload: could not restore server.dart: $e');
    }
    final active = tool;
    if (active != null && !active.exited) {
      await _killTool(active);
    }
    await outSub?.cancel();
    await errSub?.cancel();
  }
  if (failed) exit(1);
}

class _Tool {
  _Tool(this.process) {
    unawaited(
      process.exitCode.then((int code) {
        exited = true;
        exitCode = code;
      }),
    );
  }

  final Process process;
  bool exited = false;
  int? exitCode;
}

class _Response {
  const _Response(this.statusCode, this.body);

  final int statusCode;
  final String body;
}

void _step(int number, String what) {
  stdout.writeln('dev_reload: step $number: $what');
}

Map<String, String> _childEnvironment() {
  final environment = Map<String, String>.of(Platform.environment);
  environment.remove('RUNFILES_DIR');
  environment.remove('RUNFILES_MANIFEST_FILE');
  return environment;
}

String _withMsg(String source, String version) {
  final pattern = RegExp(r"(String\s+msg\(\)\s*=>\s*')[^']*(';)");
  if (!pattern.hasMatch(source)) {
    throw StateError("server.dart has no `String msg() => '...';` line");
  }
  return source.replaceFirstMapped(
    pattern,
    (Match match) => '${match[1]}$version${match[2]}',
  );
}

Future<int> _freePort() async {
  final ServerSocket socket = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = socket.port;
  await socket.close();
  return port;
}

Future<void> _sendKey(Process tool, String key) async {
  tool.stdin.write(key);
  await tool.stdin.flush();
}

Future<_Response> _get(int port, String path, Duration timeout) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..idleTimeout = const Duration(seconds: 1);
  try {
    final uri = Uri(scheme: 'http', host: '127.0.0.1', port: port, path: path);
    final HttpClientRequest request = await client.getUrl(uri).timeout(timeout);
    final HttpClientResponse response = await request.close().timeout(timeout);
    final String body = await response
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(timeout);
    return _Response(response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

Future<String> _waitForBody(
  int port,
  bool Function(String) accept, {
  required Duration timeout,
  required String description,
  _Tool? tool,
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  String? lastBody;
  Object? lastError;
  while (true) {
    if (tool != null && tool.exited) {
      throw StateError(
        'the dev tool exited with code ${tool.exitCode} before $description '
        '(last body: $lastBody, last error: $lastError)',
      );
    }
    final Duration remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw StateError(
        'timed out after ${timeout.inSeconds} s waiting for $description '
        '(last body: $lastBody, last error: $lastError)',
      );
    }
    final Duration attemptTimeout = remaining < _requestTimeout
        ? remaining
        : _requestTimeout;
    try {
      final _Response response = await _get(port, '/', attemptTimeout);
      lastBody = response.body;
      lastError = null;
      if (response.statusCode == 200 && accept(response.body)) {
        return response.body;
      }
    } on Exception catch (error) {
      lastError = error;
    }
    await Future<void>.delayed(_pollInterval);
  }
}

Future<int> _waitForPid(
  int port, {
  required Duration timeout,
  required String description,
  int? notEqualTo,
  _Tool? tool,
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  String? lastBody;
  Object? lastError;
  while (true) {
    if (tool != null && tool.exited) {
      throw StateError(
        'the dev tool exited with code ${tool.exitCode} before $description '
        '(last body: $lastBody, last error: $lastError)',
      );
    }
    final Duration remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw StateError(
        'timed out after ${timeout.inSeconds} s waiting for $description '
        '(last body: $lastBody, last error: $lastError)',
      );
    }
    final Duration attemptTimeout = remaining < _requestTimeout
        ? remaining
        : _requestTimeout;
    try {
      final _Response response = await _get(port, '/pid', attemptTimeout);
      lastBody = response.body.trim();
      lastError = null;
      final int? value = int.tryParse(lastBody);
      if (response.statusCode == 200 && value != null && value != notEqualTo) {
        return value;
      }
    } on Exception catch (error) {
      lastError = error;
    }
    await Future<void>.delayed(_pollInterval);
  }
}

Future<void> _expectBody(
  int port,
  String expected, {
  String? description,
}) async {
  final _Response response = await _get(port, '/', _requestTimeout);
  if (response.statusCode != 200 || response.body != expected) {
    throw StateError(
      'expected ${description ?? 'the body'} to be "$expected", got status '
      '${response.statusCode} and body "${response.body}"',
    );
  }
}

Future<int> _expectPid(int port) async {
  final _Response response = await _get(port, '/pid', _requestTimeout);
  final int? value = int.tryParse(response.body.trim());
  if (response.statusCode != 200 || value == null) {
    throw StateError(
      'expected /pid to answer a PID, got status ${response.statusCode} and '
      'body "${response.body}"',
    );
  }
  return value;
}

Future<void> _expectPortRefused(int port) async {
  try {
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: const Duration(seconds: 5),
    );
    socket.destroy();
  } on SocketException {
    return;
  }
  throw StateError(
    'port $port still accepts connections after the tool exited',
  );
}

Future<void> _killTool(_Tool tool) async {
  tool.process.kill();
  try {
    await tool.process.exitCode.timeout(const Duration(seconds: 15));
    return;
  } on TimeoutException {
    // Fall through to a forced kill.
  }
  tool.process.kill(ProcessSignal.sigkill);
  try {
    await tool.process.exitCode.timeout(const Duration(seconds: 5));
  } on TimeoutException {
    // Nothing more to wait for.
  }
}
