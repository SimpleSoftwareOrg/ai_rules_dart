// The launch step of the simulator checks, with a stub `xcrun` first on PATH: `launch` fails a set number of
// times (its count is kept in a file), then works. No simulator.
import 'dart:io';

import 'package:test/test.dart';

String _helper() {
  final String rel = Platform.environment['SIMCTL_LAUNCH_SH'] ?? '';
  final String? base =
      Platform.environment['RUNFILES_DIR'] ??
      Platform.environment['TEST_SRCDIR'];
  return base != null && !rel.startsWith('/') ? '$base/$rel' : rel;
}

class _Result {
  _Result(this.code, this.out, this.launches);
  final int code;
  final String out;
  final int launches;
}

/// Runs `steps` (a bash snippet) with the helper sourced and a stub `xcrun`; `launch` fails `failures` times
/// (-1: always) with "No such process", then works. `running` is what `launchctl list` prints.
Future<_Result> _run(
  String steps, {
  required int failures,
  String running = 'UIKitApplication:dev.test.app',
}) async {
  final Directory dir = Directory.systemTemp.createTempSync('simctl_launch');
  try {
    Directory('${dir.path}/bin').createSync();
    final stub = File('${dir.path}/bin/xcrun')
      ..writeAsStringSync('''
#!/usr/bin/env bash
case "\$2" in
  launch)
    n=\$(cat "${dir.path}/launches" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "${dir.path}/launches"
    if [ $failures -lt 0 ] || [ \$n -le $failures ]; then echo "No such process (try \$n)" >&2; exit 3; fi
    echo "dev.test.app: 123" ;;
  spawn) echo "$running" ;;
  list) echo '{"devices":{}}' ;;
  boot | bootstatus | install | terminate) ;;
esac
''');
    Process.runSync('chmod', <String>['+x', stub.path]);
    final ProcessResult r = await Process.run(
      'bash',
      <String>[
        '-c',
        [
          'set -o errexit -o nounset -o pipefail',
          r'fail() { echo "FAIL: $*" >&2; exit 1; }',
          'source "${_helper()}"',
          'work="${dir.path}"',
          steps,
        ].join('\n'),
      ],
      environment: <String, String>{
        'PATH': '${dir.path}/bin:${Platform.environment['PATH']}',
        'SIMCTL_LAUNCH_DELAY': '0',
        'SIMCTL_SETTLE': '0',
      },
    );
    final count = File('${dir.path}/launches');
    return _Result(
      r.exitCode,
      '${r.stdout}${r.stderr}',
      count.existsSync() ? int.parse(count.readAsStringSync().trim()) : 0,
    );
  } finally {
    dir.deleteSync(recursive: true);
  }
}

const String _start =
    'simctl_launch dev dev.test.app "\$work/launch.txt"\n'
    'simctl_check_running dev dev.test.app\n'
    'echo STARTED';

void main() {
  test(
    'a launch that fails twice and then works passes, each failure printed',
    () async {
      final _Result r = await _run(_start, failures: 2);
      expect(r.code, 0, reason: r.out);
      expect(r.launches, 3);
      expect(r.out, contains('try 1 of 5): No such process (try 1)'));
      expect(r.out, contains('try 2 of 5): No such process (try 2)'));
      expect(r.out, contains('STARTED'));
    },
  );

  test('a launch that always fails is refused with the message of simctl after 5 tries', () async {
    final _Result r = await _run(_start, failures: -1);
    expect(r.code, isNot(0));
    expect(r.launches, 5);
    expect(
      r.out,
      contains(
        'FAIL: simctl launch dev.test.app failed 5 times: No such process (try 5)',
      ),
    );
    for (var i = 1; i <= 5; i++) {
      expect(r.out, contains('try $i of 5'));
    }
    expect(r.out, isNot(contains('STARTED')));
  });

  test(
    'an app that launched but is not running is refused, with one launch',
    () async {
      final _Result r = await _run(
        _start,
        failures: 0,
        running: 'UIKitApplication:other',
      );
      expect(r.code, isNot(0));
      expect(r.launches, 1);
      expect(
        r.out,
        contains('dev.test.app is not running 10 seconds after its launch'),
      );
    },
  );
}
