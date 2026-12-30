/// Starts the adb server of an Android test on a port of its own.
///
/// The one place that does it: the test launchers, the snapshot builder and
/// the end-to-end tests that boot an emulator themselves.
library;

import 'dart:io';

const int _maxStarts = 3;

/// Runs `adb start-server` with [env], whose `ANDROID_ADB_SERVER_PORT` names
/// the port. [env] is asked before each start.
///
/// A test takes a free port and closes it again for adb. Until adb listens
/// there, another process can take it, or adb's own client can: the system may
/// give a socket that connects to the port that same port as its own, and it is
/// then connected to itself. Only when the port is the trouble does this call
/// [otherPort], which makes [env] name another one, and start again: at most
/// twice, with a line on standard error each time. Every other failure is
/// thrown at once.
Future<void> startAdbServer(
  String adbBinary, {
  required Map<String, String> Function() env,
  required Future<void> Function() otherPort,
}) async {
  final tried = <String>[];
  while (true) {
    final Map<String, String> environment = env();
    final String port = environment['ANDROID_ADB_SERVER_PORT']!;
    tried.add(port);
    final ProcessResult result = await Process.run(
      adbBinary,
      const <String>['start-server'],
      environment: environment,
      includeParentEnvironment: false,
    );
    if (result.exitCode == 0) return;
    final said = '${result.stdout}\n${result.stderr}';
    final String? conflict =
        _portConflict(said) ??
        (await _isPortInUse(int.parse(port)) ? 'port already in use' : null);
    if (conflict == null) {
      throw StateError('Failed to start the adb server on port $port:\n$said');
    }
    if (tried.length == _maxStarts) {
      throw StateError(
        'Failed to start the adb server after $_maxStarts attempts '
        '(ports tried: ${tried.join(', ')}):\n$said',
      );
    }
    stderr.writeln(
      'adb server: port $port failed ($conflict: ${said.trim()}); trying '
      'another port (attempt ${tried.length + 1}/$_maxStarts).',
    );
    await otherPort();
  }
}

/// Why the port is the trouble, by what adb says; null when it is not.
///
/// `protocol fault` is adb's word for an answer that is not from an adb
/// server. The status in it is the first four bytes: `00 00 12 04` comes from
/// an HTTP/2 server, `30 30 30 63` ("000c") is adb's own request, read back by
/// a client that is connected to itself.
String? _portConflict(String said) {
  final String lower = said.toLowerCase();
  if (lower.contains('protocol fault')) return 'protocol fault';
  if (lower.contains('address already in use') ||
      lower.contains('eaddrinuse') ||
      lower.contains('only one usage of each socket address') ||
      lower.contains('could not install *smartsocket* listener')) {
    return 'address already in use';
  }
  return null;
}

Future<bool> _isPortInUse(int port) async {
  try {
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      port,
    );
    await probe.close();
    return false;
  } on SocketException {
    return true;
  }
}
