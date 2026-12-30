/// Starts the adb server of an Android test on a port of its own.
///
/// The one place that does it: the test launchers, the snapshot builder and
/// the end-to-end tests that boot an emulator themselves.
library;

import 'dart:io';
import 'dart:math';

const int _maxStarts = 3;

/// The lowest port for an adb server: above the emulators' and the usual ones.
const int _lowestPort = 10000;

/// A free port for an adb server, from below those that the system hands out.
///
/// adb's client connects to the port until its server listens there. From the
/// ports that it hands out, the system may give the client that very port as
/// its own; the client is then connected to itself, reads its own request back
/// and fails (`protocol fault (status 30 30 30 63)`).
///
/// [handedOut] is the file in which Linux names the first and the last port
/// that it hands out. Where no port is left below them, this is one of them.
Future<int> freeAdbServerPort({
  String handedOut = '/proc/sys/net/ipv4/ip_local_port_range',
}) async {
  var first = Platform.isLinux ? 32768 : 49152;
  try {
    first = int.parse(
      File(handedOut).readAsStringSync().trim().split(RegExp(r'\s')).first,
    );
  } on FileSystemException {
    // Not Linux: the first port that macOS and Windows hand out.
  }
  // The system's choice is random, and different for tests side by side.
  final int? given = await _freePort(0);
  final random = Random((given ?? 0) << 16 ^ pid);
  for (var i = 0; first > _lowestPort && i < 100; i++) {
    final int port = _lowestPort + random.nextInt(first - _lowestPort);
    if (await _freePort(port) != null) return port;
  }
  return given ?? (throw StateError('No free port for an adb server.'));
}

/// [port], or any for 0, when it can be listened on; else null.
Future<int?> _freePort(int port) async {
  try {
    final ServerSocket probe = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      port,
    );
    final int free = probe.port;
    await probe.close();
    return free;
  } on SocketException {
    return null;
  }
}

/// Runs `adb start-server` with [env], whose `ANDROID_ADB_SERVER_PORT` names
/// the port. [env] is asked before each start.
///
/// The port is from [freeAdbServerPort], and another process can take it until
/// adb listens there. Only when the port is the trouble does this call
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
        (await _freePort(int.parse(port)) == null
            ? 'port already in use'
            : null);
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
