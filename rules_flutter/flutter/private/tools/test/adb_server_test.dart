/// Unit tests for the one start of adb that every Android test uses.
///
/// Tagged `runfiles`: only Bazel knows the package of `lib/adb_server.dart`.
@Tags(['runfiles'])
library;

import 'dart:io';

import 'package:rules_flutter_adb_server/adb_server.dart';
import 'package:test/test.dart';

typedef _Outcome = ({
  List<String> started,
  List<String> named,
  List<String> logged,
  String error,
});

/// Keeps the lines written to standard error.
class _Log implements Stdout {
  _Log(this.lines);

  final List<String> lines;

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Entry point.
void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('adb_server_test_'));
  tearDown(() => root.deleteSync(recursive: true));

  /// Starts a made-up adb that fails [failures] times with [says]. Returns
  /// the ports it was started on, and what was thrown.
  Future<_Outcome> start(
    String says, {
    required int failures,
  }) async {
    final log = File('${root.path}/log')..writeAsStringSync('');
    final adb = File('${root.path}/adb')
      ..writeAsStringSync('''
#!/bin/sh
echo "\$ANDROID_ADB_SERVER_PORT \$*" >> "${log.path}"
[ \$(wc -l < "${log.path}") -gt $failures ] && exit 0
echo "$says" >&2
exit 1
''');
    await Process.run('chmod', ['+x', adb.path]);
    final named = <String>['${await freeAdbServerPort()}'];
    final logged = <String>[];
    var error = '';
    try {
      await IOOverrides.runZoned(
        () => startAdbServer(
          adb.path,
          env: () => {
            'ANDROID_ADB_SERVER_PORT': named.last,
            'PATH': '/usr/bin:/bin',
          },
          otherPort: () async => named.add('${await freeAdbServerPort()}'),
        ),
        stderr: () => _Log(logged),
      );
    } on Object catch (caught) {
      error = '$caught';
    }
    return (
      started: log.readAsLinesSync(),
      named: named,
      logged: logged,
      error: error,
    );
  }

  Future<Set<int>> ports(String handedOut) async {
    final file = File('${root.path}/range')..writeAsStringSync(handedOut);
    return {
      for (var i = 0; i < 200; i++)
        await freeAdbServerPort(handedOut: file.path),
    };
  }

  test('a port from below those that the system hands out', () async {
    final Set<int> found = await ports('12000\t60999\n');
    expect(found, everyElement(inInclusiveRange(10000, 11999)));
    expect(found.length, greaterThan(100));
  });

  test('never a port in use', () async {
    final ServerSocket taken;
    try {
      taken = await ServerSocket.bind(InternetAddress.loopbackIPv4, 10000);
    } on SocketException catch (e) {
      // Its owner may leave it during the test.
      markTestSkipped('port 10000 is not free here: $e');
      return;
    }
    addTearDown(taken.close);
    expect(await ports('10001 60999'), isNot(contains(10000)));
  });

  test('without a port below: one that the system hands out', () async {
    expect(await ports('1024 65535'), everyElement(greaterThan(1023)));
  });

  for (final says in const [
    // adb connected to itself (main, 30 December 2026).
    'error: protocol fault (status 30 30 30 63?!)',
    'error: protocol fault (status 00 00 12 04?!)',
    'could not install *smartsocket* listener: Address already in use',
  ]) {
    test('another port after "$says"', () async {
      final _Outcome result = await start(says, failures: 2);
      expect(result.error, isEmpty);
      expect(result.named, hasLength(3));
      expect(result.started, [
        for (final port in result.named) '$port start-server',
      ]);
      expect(result.logged, [
        allOf(contains(result.named[0]), contains(says), contains('2/3')),
        allOf(contains(result.named[1]), contains(says), contains('3/3')),
      ]);
    });
  }

  test('three starts and no more; the error names their ports', () async {
    final _Outcome result = await start(
      'error: protocol fault (status 30 30 30 63?!)',
      failures: 9,
    );
    expect(result.started, hasLength(3));
    expect(result.error, contains(result.named.join(', ')));
    expect(result.error, contains('status 30 30 30 63'));
  });

  for (final says in const [
    'error: device offline',
    "error: device 'emulator-5554' not found",
    'adb: failed to check server version: cannot connect to daemon',
  ]) {
    test('no second start after "$says"', () async {
      final _Outcome result = await start(says, failures: 1);
      expect(result.started, hasLength(1));
      expect(result.logged, isEmpty);
      expect(result.error, contains(says));
    });
  }
}
