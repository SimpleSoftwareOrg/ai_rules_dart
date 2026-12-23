/// Runs a `flutter_test` with `--debug` and asks its VM service for CPU samples,
/// as the CPU profiler of DevTools does.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

Future<void> main() async {
  final runfiles = Runfiles.create();
  final String test = runfiles.rlocation(
    Platform.environment['DEBUG_RUN_TEST']!,
  );
  final Process process = await Process.start(
    test,
    ['--debug'],
    // `--debug` is for `bazel run`, which sets this.
    environment: {'BUILD_WORKSPACE_DIRECTORY': Directory.current.path},
  );
  try {
    final uri = Completer<Uri>();
    unawaited(process.stderr.pipe(stderr));
    final Future<void> output = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((line) {
          stdout.writeln(line);
          const before = 'The Dart VM service is listening on ';
          if (line.startsWith(before) && !uri.isCompleted) {
            uri.complete(Uri.parse(line.substring(before.length)));
          }
        })
        .whenComplete(() {
          if (!uri.isCompleted) {
            uri.completeError(StateError('no VM service address was printed'));
          }
        });
    final _VmService service = await _VmService.connect(await uri.future);
    final int samples = await _readSamples(service);
    stdout.writeln('$samples CPU samples');
    final int code = await process.exitCode;
    await output;
    await stdout.flush();
    // The WebSocket to the ended test can stay open and hold this process.
    exit(code);
  } finally {
    process.kill();
  }
}

/// Resumes the paused test, waits for CPU samples and lets the test finish.
Future<int> _readSamples(_VmService service) async {
  final String isolate = await _poll(() async {
    final Map<String, dynamic> vm = await service.call('getVM');
    final isolates = vm['isolates'] as List<dynamic>;
    if (isolates.isEmpty) return null;
    return (isolates.first as Map<String, dynamic>)['id'] as String;
  });
  final Map<String, Object> target = {'isolateId': isolate};
  await _poll(() async {
    final Map<String, dynamic> state = await service.call('getIsolate', target);
    final event = state['pauseEvent'] as Map<String, dynamic>?;
    return event?['kind'] == 'PauseStart' ? true : null;
  });
  await service.call('resume', target);
  final int samples = await _poll(() async {
    final Map<String, dynamic> reply = await service.call('getCpuSamples', {
      ...target,
      'timeOriginMicros': 0,
      'timeExtentMicros': 1 << 52,
    });
    final count = reply['sampleCount'] as int;
    return count > 0 ? count : null;
  });
  const finish = 'ext.debug_run.finish';
  await _poll(() async {
    final Map<String, dynamic> state = await service.call('getIsolate', target);
    final extensions = state['extensionRPCs'] as List<dynamic>?;
    return (extensions?.contains(finish) ?? false) ? true : null;
  });
  // The test may end before it answers.
  service.send(finish, target);
  return samples;
}

/// Asks [read] again until it answers; Bazel's timeout ends a wait for nothing.
Future<T> _poll<T extends Object>(Future<T?> Function() read) async {
  while (true) {
    final T? value = await read();
    if (value != null) return value;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// One request at a time over the VM service's WebSocket.
class _VmService {
  _VmService._(this._socket) : _replies = StreamIterator<dynamic>(_socket);

  static Future<_VmService> connect(Uri uri) async => _VmService._(
    await WebSocket.connect(
      uri.replace(scheme: 'ws', path: '${uri.path}ws').toString(),
    ),
  );

  final WebSocket _socket;
  final StreamIterator<dynamic> _replies;
  int _id = 0;

  /// Sends a request and returns its id.
  String send(String method, Map<String, Object> params) {
    final id = '${++_id}';
    _socket.add(
      json.encode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    return id;
  }

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object> params = const {},
  ]) async {
    final String id = send(method, params);
    while (await _replies.moveNext()) {
      final reply =
          json.decode(_replies.current as String) as Map<String, dynamic>;
      if (reply['id'] != id) continue;
      if (reply['error'] case final Object error) {
        throw StateError('$method failed: $error');
      }
      return reply['result'] as Map<String, dynamic>;
    }
    throw StateError('the VM service closed before it answered $method');
  }
}
