/// VM-service coverage collection for the `flutter_test` Bazel driver.
///
/// Reuses the same VM service JSON-RPC scaffolding the old `dart`-based
/// runner had, but pointed at flutter_tester instead of the Dart SDK binary.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'test_support.dart';

/// Early VM-service WebSocket connection warmed up with one `getVM` request
/// while the test suite loads.
///
/// Opening the connection and issuing the first `getVM` causes `flutter_tester`
/// to compile its VM service code concurrently with suite startup rather than
/// waiting after the last test finishes. Subscribes to no VM service streams so
/// running tests cannot observe side effects.
///
/// Any error from connecting or from the warm-up `getVM` is captured and
/// surfaced only when [collectCoverage] awaits the connection; if collection is
/// skipped (for example on an early tester exit), [close] cleans up any open
/// socket without raising an unhandled async error.
class CoverageConnection {
  /// Starts connecting to the VM service at [httpUri] and sends a single
  /// warm-up `getVM` request without waiting for it to finish.
  CoverageConnection.open(Uri httpUri) {
    _ready = _openSession(httpUri)
        .then<_OpenOutcome>(_OpenSuccess.new, onError: _OpenFailure.new)
        .whenComplete(() {
          _openDone = true;
        });
  }

  late final Future<_OpenOutcome> _ready;
  WebSocket? _ws;
  _VmServiceRpc? _rpc;
  bool _closed = false;
  bool _openDone = false;
  bool _closingTransport = false;
  Future<void>? _closeFuture;

  Future<_VmServiceRpc?> _openSession(Uri httpUri) async {
    _ws = await _connectVmServiceWebSocket(httpUri);
    var handedOff = false;
    try {
      if (_closed) return null;
      final rpc = _VmServiceRpc(_ws!);
      _rpc = rpc;
      await rpc.call('getVM');
      if (_closed) return null;
      handedOff = true;
      return rpc;
    } finally {
      if (!handedOff) {
        await _closeTransport();
      }
    }
  }

  Future<_VmServiceRpc> _readyRpc() async {
    if (_closed) {
      throw StateError('VM service coverage connection is closed');
    }
    final _OpenOutcome outcome = await _ready;
    if (_closed) {
      throw StateError('VM service coverage connection is closed');
    }
    switch (outcome) {
      case _OpenFailure(:final error, :final stackTrace):
        Error.throwWithStackTrace(error, stackTrace);
      case _OpenSuccess(:final rpc):
        if (rpc == null) {
          throw StateError('VM service coverage connection is closed');
        }
        return rpc;
    }
  }

  /// Closes any open WebSocket and RPC listener, cancelling an in-flight
  /// warm-up cleanly. Safe to call multiple times.
  Future<void> close() => _closeFuture ??= _doClose();

  Future<void> _doClose() async {
    _closed = true;
    final bool shouldAwaitReady = _ws != null || _openDone;
    await _closeTransport();
    if (shouldAwaitReady) {
      await _ready;
    }
  }

  Future<void> _closeTransport() async {
    if (_closingTransport || (_rpc == null && _ws == null)) return;
    _closingTransport = true;
    final _VmServiceRpc? rpc = _rpc;
    _rpc = null;
    // Fail pending RPCs before closing the WebSocket so callers unwind
    // immediately, but keep the stream subscription alive until after
    // `ws.close()` so `dart:io` can read the peer's close-ack frame.
    rpc?.abort();
    if (_ws != null) {
      try {
        await _ws!.close();
      } on IOException catch (_) {
        // Best-effort close on an already-closed or broken peer socket.
      }
      _ws = null;
    }
    await rpc?.close();
  }
}

sealed class _OpenOutcome {
  const _OpenOutcome();
}

final class _OpenSuccess extends _OpenOutcome {
  const _OpenSuccess(this.rpc);

  final _VmServiceRpc? rpc;
}

final class _OpenFailure extends _OpenOutcome {
  const _OpenFailure(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

/// Collects an LCOV report from every isolate the VM service lists.
///
/// Public so `flutter_test_runner_test.dart` can drive it against a fake VM
/// service; the only other caller is the test runner, which calls it once
/// the suite has run and before the tester is told to close.
///
/// Every failure propagates. The caller turns one into `failed to collect
/// coverage: …` and exits non-zero, which is the only honest answer available:
/// a report missing an isolate — or missing one file within an isolate — is
/// indistinguishable from a complete one once written, so a run that drops
/// part of its coverage reads as a run that simply exercised less code. That
/// sends someone to write tests that already exist, or passes a coverage bar
/// that was never actually met.
///
/// Per-isolate failures must not be swallowed. A bare catch cannot tell an
/// exited isolate from anything else, so it equally hides every RPC error and
/// every `TypeError` thrown by
/// [_formatLcov] casting a malformed report. And the scenario it named does
/// not arise here: collection runs before the suite is told to close, so the
/// isolates `getVM` just listed are alive by construction — measured at one
/// isolate, collected without error, on the `hello_coverage_test` path that is
/// the only coverage run in the repo.
///
/// [libraries] scopes the request: URI prefixes passed to the VM as
/// `libraryFilters`, so only the test's own code is compiled and reported. An
/// empty list sends no filter and collects every library the VM can see.
///
/// When [connection] is provided, waits for its early connect and warm-up
/// `getVM` (surfacing any captured error), then issues a fresh `getVM` so the
/// isolate list reflects the finished suite, and closes [connection] on exit.
Future<String> collectCoverage(
  Uri httpUri,
  List<String> libraries, {
  CoverageConnection? connection,
}) async {
  if (connection != null) {
    try {
      final _VmServiceRpc rpc = await connection._readyRpc();
      return await _collectWithRpc(rpc, libraries);
    } finally {
      await connection.close();
    }
  }
  final WebSocket ws = await _connectVmServiceWebSocket(httpUri);
  final rpc = _VmServiceRpc(ws);
  try {
    return await _collectWithRpc(rpc, libraries);
  } finally {
    rpc.abort();
    await teardownQuietly(ws.close);
    await rpc.close();
  }
}

Future<String> _collectWithRpc(
  _VmServiceRpc rpc,
  List<String> libraries,
) async {
  final Map<String, dynamic> vm = await rpc.call('getVM');
  final List<dynamic> isolates = (vm['isolates'] as List?) ?? const [];
  final lines = <String>[];
  for (final iso in isolates) {
    final id = (iso as Map)['id'] as String;
    final Map<String, dynamic> report = await rpc.call('getSourceReport', {
      'isolateId': id,
      'reports': const ['Coverage'],
      'forceCompile': true,
      'reportLines': true,
      if (libraries.isNotEmpty) 'libraryFilters': libraries,
    });
    _formatLcov(report, lines);
  }
  return lines.join('\n');
}

Future<WebSocket> _connectVmServiceWebSocket(Uri httpUri) {
  final Uri wsUri = httpUri.replace(
    scheme: httpUri.scheme == 'https' ? 'wss' : 'ws',
    path: '${httpUri.path}ws',
  );
  return WebSocket.connect(wsUri.toString());
}

class _VmServiceRpc {
  _VmServiceRpc(this._ws) {
    _sub = _ws.listen(
      _onMessage,
      onError: (Object error, StackTrace stackTrace) {
        _terminalError ??= error;
        _terminalStackTrace ??= stackTrace;
        _failPending(error, stackTrace);
      },
      onDone: () {
        _terminalError ??= const WebSocketException(
          'VM service connection closed',
        );
        _terminalStackTrace ??= StackTrace.current;
        _failPending(_terminalError!, _terminalStackTrace);
      },
      cancelOnError: true,
    );
  }

  final WebSocket _ws;
  late final StreamSubscription<dynamic> _sub;
  final _pending = <String, Completer<Map<String, dynamic>>>{};
  int _id = 1;
  bool _closed = false;
  Object? _terminalError;
  StackTrace? _terminalStackTrace;

  void _onMessage(dynamic raw) {
    final m = json.decode(raw as String) as Map<String, dynamic>;
    final id = m['id']?.toString();
    if (id != null) {
      _pending.remove(id)?.complete(m);
    }
  }

  void _failPending(Object error, [StackTrace? stackTrace]) {
    if (_pending.isEmpty) return;
    final List<Completer<Map<String, dynamic>>> pending = _pending.values
        .toList();
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) {
        c.completeError(error, stackTrace);
      }
    }
  }

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    if (_terminalError != null) {
      Error.throwWithStackTrace(
        _terminalError!,
        _terminalStackTrace ?? StackTrace.current,
      );
    }
    if (_closed) {
      throw StateError('VM service connection closed before $method');
    }
    final id = '${_id++}';
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    var sent = false;
    try {
      _ws.add(
        json.encode({
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          if (params != null) 'params': params,
        }),
      );
      sent = true;
    } finally {
      if (!sent) _pending.remove(id);
    }
    final Map<String, dynamic> response = await c.future;
    if (response.containsKey('error')) {
      throw StateError('VM service error on $method: ${response['error']}');
    }
    return response['result'] as Map<String, dynamic>;
  }

  void abort() {
    _closed = true;
    _failPending(StateError('VM service connection closed'));
  }

  Future<void> close() async {
    abort();
    await _sub.cancel();
  }
}

void _formatLcov(Map<String, dynamic> report, List<String> lines) {
  final List<dynamic> scripts = (report['scripts'] as List?) ?? const [];
  final List<dynamic> ranges = (report['ranges'] as List?) ?? const [];

  final scriptUris = <int, String>{};
  for (var i = 0; i < scripts.length; i++) {
    final Map<String, dynamic> s = (scripts[i] as Map).cast<String, dynamic>();
    scriptUris[i] = s['uri'] as String;
  }

  final perScript = <int, Map<int, int>>{};
  _accumulateLineCoverage(ranges, scriptUris, perScript);

  for (final MapEntry<int, Map<int, int>> entry in perScript.entries) {
    _renderScriptCoverage(scriptUris[entry.key]!, entry.value, lines);
  }
}

/// Folds a source report's line hits and misses per script across ranges,
/// skipping `dart:` SDK scripts (which carry no user code to attribute) and
/// non-positive line numbers.
void _accumulateLineCoverage(
  List<dynamic> ranges,
  Map<int, String> scriptUris,
  Map<int, Map<int, int>> perScript,
) {
  for (final range in ranges) {
    final scriptIndex = (range as Map)['scriptIndex'] as int?;
    if (scriptIndex == null) continue;
    final String? uri = scriptUris[scriptIndex];
    if (uri == null || uri.startsWith('dart:')) continue;
    final Map<String, dynamic>? coverage = (range['coverage'] as Map?)
        ?.cast<String, dynamic>();
    if (coverage == null) continue;
    final Map<int, int> lineHits = perScript.putIfAbsent(
      scriptIndex,
      () => <int, int>{},
    );
    for (final int line
        in (coverage['hits'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      lineHits[line] = (lineHits[line] ?? 0) + 1;
    }
    for (final int line
        in (coverage['misses'] as List?)?.cast<int>() ?? const <int>[]) {
      if (line <= 0) continue;
      lineHits.putIfAbsent(line, () => 0);
    }
  }
}

/// Appends one script's LCOV record from its accumulated line hit counts,
/// skipping scripts with no coverable lines.
void _renderScriptCoverage(
  String uri,
  Map<int, int> lineHits,
  List<String> lines,
) {
  if (lineHits.isEmpty) return;

  final String path = uri.startsWith('file://')
      ? Uri.parse(uri).toFilePath()
      : uri;

  lines.add('SF:$path');
  final List<MapEntry<int, int>> sorted = lineHits.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  for (final lh in sorted) {
    lines.add('DA:${lh.key},${lh.value}');
  }
  lines.add('end_of_record');
}
