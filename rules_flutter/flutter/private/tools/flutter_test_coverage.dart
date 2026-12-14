/// VM-service coverage collection for the `flutter_test` Bazel driver.
///
/// Reuses the same VM service JSON-RPC scaffolding the old `dart`-based
/// runner had, but pointed at flutter_tester instead of the Dart SDK binary.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
/// [connection] is a connection opened before, by [CoverageConnection.open].
Future<String> collectCoverage(
  Uri httpUri,
  List<String> libraries, {
  Future<CoverageConnection>? connection,
}) async {
  if (Platform.environment['OPTLAB_COV'] == 'http') {
    return _collectOverHttp(httpUri, libraries);
  }
  final CoverageConnection service =
      await (connection ?? CoverageConnection.open(httpUri));
  coverageMark?.call('service connected');
  try {
    final _VmServiceRpc rpc = service._rpc;
    final Map<String, dynamic> vm = await rpc.call('getVM');
    coverageMark?.call('isolates listed');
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
      coverageMark?.call('source report');
      _formatLcov(report, lines);
    }
    return lines.join('\n');
  } finally {
    await service.close();
  }
}

/// Lab only: told when a step of the collection ended.
void Function(String step)? coverageMark;

/// A connection to the VM service of a tester.
///
/// The first connection and the first request cost the tester's service
/// isolate the compile of its own HTTP, WebSocket and JSON code. Opened while
/// the suite still loads and runs, the collection does not wait for that.
class CoverageConnection {
  CoverageConnection._(this._ws) : _rpc = _VmServiceRpc(_ws);

  /// Connects to the VM service at [httpUri] and asks it one thing.
  static Future<CoverageConnection> open(
    Uri httpUri, {
    bool warm = false,
  }) async {
    final connection = CoverageConnection._(
      await _connectVmServiceWebSocket(httpUri),
    );
    if (warm) await connection._rpc.call('getVM');
    return connection;
  }

  final WebSocket _ws;
  final _VmServiceRpc _rpc;

  /// Closes the socket.
  Future<void> close() => _ws.close();
}

/// Lab only: the same two requests as plain HTTP GETs.
Future<String> _collectOverHttp(Uri httpUri, List<String> libraries) async {
  final client = HttpClient();
  Future<Map<String, dynamic>> get(String method, [Map<String, String>? query]) async {
    final HttpClientRequest request = await client.getUrl(
      httpUri.replace(path: '${httpUri.path}$method', queryParameters: query),
    );
    final String body = await utf8.decodeStream(await request.close());
    final answer = json.decode(body) as Map<String, dynamic>;
    if (answer['result'] == null) throw StateError('$method: $body');
    return answer['result'] as Map<String, dynamic>;
  }

  try {
    final Map<String, dynamic> vm = await get('getVM');
    coverageMark?.call('isolates listed');
    final lines = <String>[];
    for (final iso in vm['isolates'] as List) {
      final Map<String, dynamic> report = await get('getSourceReport', {
        'isolateId': (iso as Map)['id'] as String,
        'reports': '[Coverage]',
        'forceCompile': 'true',
        'reportLines': 'true',
        if (libraries.isNotEmpty) 'libraryFilters': '[${libraries.join(', ')}]',
      });
      coverageMark?.call('source report');
      _formatLcov(report, lines);
    }
    return lines.join('\n');
  } finally {
    client.close(force: true);
  }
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
    _sub = _ws.listen(_onMessage);
  }

  final WebSocket _ws;
  late final StreamSubscription<dynamic> _sub;
  final _pending = <String, Completer<Map<String, dynamic>>>{};
  int _id = 1;

  void _onMessage(dynamic raw) {
    final m = json.decode(raw as String) as Map<String, dynamic>;
    final id = m['id']?.toString();
    if (id != null && _pending.containsKey(id)) {
      _pending[id]!.complete(m);
    }
  }

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, dynamic>? params,
  ]) {
    final id = '${_id++}';
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    _ws.add(
      json.encode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        if (params != null) 'params': params,
      }),
    );
    return c.future.then((response) {
      _pending.remove(id);
      if (response.containsKey('error')) {
        throw StateError('VM service error on $method: ${response['error']}');
      }
      return response['result'] as Map<String, dynamic>;
    });
  }

  Future<void> close() async {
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

  final perScript = <int, ({List<int> hits, List<int> misses})>{};
  _accumulateLineCoverage(ranges, scriptUris, perScript);

  for (final MapEntry<int, ({List<int> hits, List<int> misses})> entry
      in perScript.entries) {
    _renderScriptCoverage(scriptUris[entry.key]!, entry.value, lines);
  }
}

/// Folds a source report's hit and missed lines per script, skipping
/// `dart:` SDK scripts, which carry no user code to attribute.
void _accumulateLineCoverage(
  List<dynamic> ranges,
  Map<int, String> scriptUris,
  Map<int, ({List<int> hits, List<int> misses})> perScript,
) {
  for (final range in ranges) {
    final scriptIndex = (range as Map)['scriptIndex'] as int?;
    if (scriptIndex == null) continue;
    final String? uri = scriptUris[scriptIndex];
    if (uri == null || uri.startsWith('dart:')) continue;
    final Map<String, dynamic>? coverage = (range['coverage'] as Map?)
        ?.cast<String, dynamic>();
    if (coverage == null) continue;
    final ({List<int> hits, List<int> misses}) entry = perScript.putIfAbsent(
      scriptIndex,
      () => (hits: <int>[], misses: <int>[]),
    );
    entry.hits.addAll((coverage['hits'] as List?)?.cast<int>() ?? const []);
    entry.misses.addAll((coverage['misses'] as List?)?.cast<int>() ?? const []);
  }
}

/// Appends one script's LCOV record. A line with a hit anywhere is a hit.
void _renderScriptCoverage(
  String uri,
  ({List<int> hits, List<int> misses}) covered,
  List<String> lines,
) {
  final lineHits = <int, int>{};
  for (final int line in covered.hits) {
    lineHits[line] = (lineHits[line] ?? 0) + 1;
  }
  for (final int line in covered.misses) {
    lineHits.putIfAbsent(line, () => 0);
  }

  if (lineHits.isEmpty) return;

  lines.add('SF:${uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri}');
  final List<MapEntry<int, int>> sorted = lineHits.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  for (final lh in sorted) {
    lines.add('DA:${lh.key},${lh.value}');
  }
  lines.add('end_of_record');
}
