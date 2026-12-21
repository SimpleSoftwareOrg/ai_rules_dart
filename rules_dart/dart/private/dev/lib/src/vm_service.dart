/// Minimal Dart VM service client for reloading kernels.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:rules_dart_dev/src/reload.dart';

const String _serviceMarker = 'The Dart VM service is listening on ';
const String _devToolsMarker =
    'The Dart DevTools debugger and profiler is available at: ';

/// Parses the VM service address from a VM output [line], or null.
Uri? vmServiceUriFromLine(String line) {
  for (final marker in <String>[_serviceMarker, 'Observatory listening on ']) {
    final int at = line.indexOf(marker);
    if (at < 0) continue;
    final String text = line.substring(at + marker.length).trim();
    final Uri? uri = Uri.tryParse(text);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) return uri;
  }
  return null;
}

/// Parses the DevTools URL from a VM output [line], or null.
String? devToolsUrlFromLine(String line) {
  final int at = line.indexOf(_devToolsMarker);
  if (at < 0) return null;
  final String url = line.substring(at + _devToolsMarker.length).trim();
  return url.isEmpty ? null : url;
}

/// Turns a VM service HTTP address into its WebSocket endpoint.
Uri vmServiceWebSocketUri(Uri serviceUri) {
  final segments = <String>[
    for (final String segment in serviceUri.pathSegments)
      if (segment.isNotEmpty) segment,
    'ws',
  ];
  final String scheme = switch (serviceUri.scheme) {
    'https' => 'wss',
    'wss' => 'wss',
    _ => 'ws',
  };
  return serviceUri.replace(scheme: scheme, pathSegments: segments);
}

/// Picks one isolate id per non-system isolate group in a `getVM` result.
List<String> isolateGroupRepresentatives(Map<String, Object?> vm) {
  final Object? rawIsolates = vm['isolates'];
  if (rawIsolates is! List) return const <String>[];
  final representatives = <String, String>{};
  for (final Object? raw in rawIsolates) {
    if (raw is! Map) continue;
    final Map<String, Object?> isolate = raw.cast<String, Object?>();
    if (isolate['isSystemIsolate'] == true) continue;
    final Object? id = isolate['id'];
    if (id is! String || id.isEmpty) continue;
    final Object? groupId = isolate['isolateGroupId'];
    final String group = groupId is String && groupId.isNotEmpty ? groupId : id;
    representatives.putIfAbsent(group, () => id);
  }
  return representatives.values.toList();
}

/// Describes why a `reloadSources` result failed.
String reloadFailureReason(Object? result) {
  if (result is Map) {
    final Object? details = result['details'];
    if (details is Map) {
      final reasons = <String>[];
      for (final MapEntry<Object?, Object?> entry in details.entries) {
        final String key = '${entry.key}'.toLowerCase();
        if (!key.contains('error') &&
            !key.contains('fail') &&
            !key.contains('reason') &&
            !key.contains('message')) {
          continue;
        }
        final Object? value = entry.value;
        if (value == null || '$value'.isEmpty) continue;
        reasons.add('${entry.key}: $value');
      }
      if (reasons.isNotEmpty) return reasons.join(', ');
      return jsonEncode(details);
    }
    final Object? message = result['error'] ?? result['message'];
    if (message != null && '$message'.isNotEmpty) return '$message';
    return jsonEncode(result);
  }
  if (result == null) return 'the VM service returned no reload report';
  return jsonEncode(result);
}

/// An error speaking to the VM service.
class VmServiceException implements Exception {
  /// Creates a failure with [message].
  VmServiceException(this.message);

  /// What failed.
  final String message;

  @override
  String toString() => message;
}

/// A live JSON-RPC connection to the Dart VM service.
class VmServiceClient {
  VmServiceClient._(this._socket);

  final WebSocket _socket;
  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  int _nextId = 0;
  bool _open = true;
  int? _pid;

  /// The VM's process id, when the service reported one.
  int? get pid => _pid;

  /// Whether the connection is still open.
  bool get isOpen => _open;

  /// Connects to [serviceUri], retrying until [timeout].
  static Future<VmServiceClient> connect(
    Uri serviceUri, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final Uri wsUri = vmServiceWebSocketUri(serviceUri);
    final watch = Stopwatch()..start();
    Object? lastError;
    while (true) {
      WebSocket? socket;
      try {
        socket = await WebSocket.connect(
          '$wsUri',
          compression: CompressionOptions.compressionOff,
        ).timeout(const Duration(seconds: 5));
        final client = VmServiceClient._(socket);
        socket.listen(
          client._onMessage,
          onDone: client._onDone,
          onError: client._onError,
        );
        await client.getVm().timeout(const Duration(seconds: 5));
        return client;
      } on Exception catch (e) {
        lastError = e;
        if (socket != null) {
          try {
            await socket.close();
          } on Exception {
            // The socket is already unusable.
          }
        }
      }
      if (watch.elapsed >= timeout) {
        throw VmServiceException(
          'cannot connect to VM service at $wsUri within $timeout: $lastError',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Calls [method] with [params] and returns its result.
  Future<Object?> call(String method, [Map<String, Object?>? params]) {
    if (!_open) {
      return Future<Object?>.error(
        VmServiceException('the VM service connection is closed'),
      );
    }
    final int id = ++_nextId;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    _socket.add(
      jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': ?params,
      }),
    );
    return completer.future.then<Object?>((Map<String, Object?> response) {
      final Object? error = response['error'];
      if (error != null) throw VmServiceException(_errorMessage(error));
      return response['result'];
    });
  }

  /// Reads the current VM state.
  Future<Map<String, Object?>> getVm() async {
    final Object? result = await call('getVM');
    if (result is! Map) {
      throw VmServiceException('getVM returned $result');
    }
    final Map<String, Object?> vm = result.cast<String, Object?>();
    final Object? rawPid = vm['pid'];
    if (rawPid is int) _pid = rawPid;
    return vm;
  }

  /// Reloads [rootLibUri] into every non-system isolate group.
  Future<ReloadOutcome> reloadSources({
    required String rootLibUri,
    bool force = true,
  }) async {
    final Map<String, Object?> vm;
    try {
      vm = await getVm();
    } on Exception catch (e) {
      return ReloadOutcome.rejected('could not list VM isolates: $e');
    }
    final List<String> isolates = isolateGroupRepresentatives(vm);
    if (isolates.isEmpty) {
      return const ReloadOutcome.rejected(
        'the VM has no isolate group to reload',
      );
    }
    for (final isolateId in isolates) {
      final where = isolates.length > 1 ? ' (isolate $isolateId)' : '';
      try {
        final Object? result = await call('reloadSources', <String, Object?>{
          'isolateId': isolateId,
          'rootLibUri': rootLibUri,
          'force': force,
        });
        final bool success = result is Map && result['success'] == true;
        if (!success) {
          return ReloadOutcome.rejected('${reloadFailureReason(result)}$where');
        }
      } on Exception catch (e) {
        return ReloadOutcome.rejected('$e$where');
      }
    }
    return const ReloadOutcome.success();
  }

  /// Closes the connection.
  Future<void> dispose() async {
    final List<Completer<Map<String, Object?>>> pending = _pending.values
        .toList();
    _pending.clear();
    _open = false;
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(
          VmServiceException('the VM service connection closed'),
        );
      }
    }
    try {
      await _socket.close(1000, 'dev disconnected');
    } on Exception {
      // The socket is already closed.
    }
  }

  void _onMessage(dynamic data) {
    final String text;
    if (data is String) {
      text = data;
    } else if (data is List<int>) {
      text = utf8.decode(data, allowMalformed: true);
    } else {
      return;
    }
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) return;
    final Map<String, Object?> response = decoded.cast<String, Object?>();
    final Object? id = response['id'];
    if (id is! int) return;
    final Completer<Map<String, Object?>>? completer = _pending.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete(response);
    }
  }

  void _onDone() => _failPending('the VM service connection closed');

  void _onError(Object error, StackTrace stackTrace) =>
      _failPending('the VM service connection failed: $error');

  void _failPending(String message) {
    if (!_open) return;
    _open = false;
    final List<Completer<Map<String, Object?>>> pending = _pending.values
        .toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(VmServiceException(message));
      }
    }
  }

  static String _errorMessage(Object error) {
    if (error is Map) {
      final Map<String, Object?> map = error.cast<String, Object?>();
      final Object? message = map['message'];
      if (message != null) return '$message';
      return jsonEncode(map);
    }
    return '$error';
  }
}
