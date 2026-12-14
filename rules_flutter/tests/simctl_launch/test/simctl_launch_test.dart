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
  _Result(this.code, this.out, this.launches, this.shutdowns);
  final int code;
  final String out;
  final int launches;
  final List<String> shutdowns;
}

/// Runs `steps` (a bash snippet) with the helper sourced and a stub `xcrun`; `launch` fails `failures` times
/// (-1: always) with "No such process", then works. The app is a real process, a `sleep`: it stays up, or is killed
/// before the launch returns (`diesAtQuery` 0) or at that log query. `logLine` is when the app wrote its Firebase
/// line: at the `launch` that worked, at the `first` try (which started the app although it failed), or long before
/// (`old`); or another process wrote it, at the launch (`foreign`). The log shows it from query `lineAtQuery` on;
/// the query `hangsAtQuery` never ends by itself. `settle` is how long the app must stay up, `logDelay` the time between two queries, in seconds. `delay` is the time between two tries, in seconds,
/// `deadline` that of the wait for the line.
Future<_Result> _run(
  String steps, {
  required int failures,
  int? diesAtQuery,
  int lineAtQuery = 1,
  int? hangsAtQuery,
  int deadline = 20,
  int settle = 0,
  int logDelay = 0,
  bool bootedBefore = false,
  String logLine = 'launch',
  int delay = 0,
}) async {
  final Directory dir = Directory.systemTemp.createTempSync('simctl_launch');
  final bootedState = bootedBefore ? 'Booted' : 'Shutdown';
  final Process app = await Process.start('sleep', ['300']);
  if (diesAtQuery == 0) {
    app.kill();
    await app.exitCode;
  }
  try {
    Directory('${dir.path}/bin').createSync();
    final stub = File('${dir.path}/bin/xcrun')
      ..writeAsStringSync('''
#!/usr/bin/env bash
case "\$2" in
  launch)
    n=\$(cat "${dir.path}/launches" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "${dir.path}/launches"
    [ \$n -gt 1 ] || date '+%Y-%m-%d %H:%M:%S' > "${dir.path}/first"
    if [ $failures -lt 0 ] || [ \$n -le $failures ]; then echo "No such process (try \$n)" >&2; exit 3; fi
    date '+%Y-%m-%d %H:%M:%S' > "${dir.path}/launched"
    echo "dev.test.app: ${app.pid}" ;;
  spawn)
    if [ "\$4" = log ]; then
      # `log show --start T`: the Firebase line, shown only when T is at or before its stamp. The query without a
      # text (everything the app logged) shows a line of its own.
      case "\$*" in *CONTAINS*) ;; *) echo "now app[${app.pid}:2] other line"; exit 0 ;; esac
      q=\$(cat "${dir.path}/queries" 2>/dev/null || echo 0); q=\$((q + 1)); echo \$q > "${dir.path}/queries"
      [ \$q -ne ${diesAtQuery ?? -1} ] || kill ${app.pid}
      [ \$q -ne ${hangsAtQuery ?? -1} ] || exec sleep 100
      [ \$q -ge $lineAtQuery ] || exit 0
      # The predicate may name the process that the line must come from.
      writer=${logLine == 'foreign' ? 1 : app.pid}
      case "\$*" in *"processIdentifier == \$writer "*) ;; *processIdentifier*) exit 0 ;; esac
      start=""; while [ \$# -gt 0 ]; do [ "\$1" = --start ] && start="\$2"; shift; done
      ts="2000-01-01 00:00:00"; case "$logLine" in launch | foreign) ts=\$(cat "${dir.path}/launched") ;; esac
      [ "$logLine" = first ] && ts=\$(cat "${dir.path}/first")
      [ -n "\$start" ] && ! [[ "\$start" > "\$ts" ]] && echo "\$ts app[\$writer:2] [FirebaseCore] configured"
    fi ;;
  list) echo "    iPhone (dev) ($bootedState)" ;;
  shutdown) echo "\$3" >> "${dir.path}/shutdowns" ;;
  uninstall) echo "\$*" >> "${dir.path}/installs"; exit 1 ;;
  # Keeps the files that are there, as the real one does when size and date are the same.
  # (POSIX tools only: GNU `cp -n` warns, and the warning would be part of the output.)
  install)
    echo "\$*" >> "${dir.path}/installs"
    (cd "\$4" && find . -type f) | while IFS= read -r f; do
      t="${dir.path}/on_device/\$f"
      [ -e "\$t" ] || { mkdir -p "\$(dirname "\$t")"; cat "\$4/\$f" > "\$t"; }
    done ;;
  get_app_container) echo "${dir.path}/on_device" ;;
  boot | bootstatus | terminate) ;;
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
          // What the checks do: shut down, on every exit, a device that they booted.
          "trap 'simctl_cleanup' EXIT",
          steps,
        ].join('\n'),
      ],
      environment: <String, String>{
        'PATH': '${dir.path}/bin:${Platform.environment['PATH']}',
        'SIMCTL_LAUNCH_DELAY': '$delay',
        'SIMCTL_SETTLE': '$settle',
        'SIMCTL_LOG_DELAY': '$logDelay',
        'SIMCTL_LOG_DEADLINE': '$deadline',
        'SIMCTL_LOG_QUERY_LIMIT': '${hangsAtQuery == null ? 60 : 1}',
      },
    );
    final count = File('${dir.path}/launches');
    return _Result(
      r.exitCode,
      '${r.stdout}${r.stderr}',
      count.existsSync() ? int.parse(count.readAsStringSync().trim()) : 0,
      File('${dir.path}/shutdowns').existsSync()
          ? File('${dir.path}/shutdowns').readAsLinesSync()
          : <String>[],
    );
  } finally {
    app.kill();
    dir.deleteSync(recursive: true);
  }
}

const String _start =
    'simctl_boot dev\n'
    'simctl_launch dev dev.test.app "\$work/launch.txt"\n'
    'simctl_check_running dev.test.app\n'
    'echo STARTED';

const String _log =
    'simctl_boot dev\n'
    'simctl_launch dev dev.test.app "\$work/launch.txt"\n'
    'simctl_wait_for_log dev "[FirebaseCore]" "\$work/log.txt" || fail "\$simctl_log_why"\n'
    'echo FOUND';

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
        diesAtQuery: 0,
      );
      expect(r.code, isNot(0));
      expect(r.launches, 1);
      expect(
        r.out,
        matches(
          r'FAIL: dev\.test\.app \(pid \d+\) is not running \d+ s after its launch',
        ),
      );
    },
  );

  test(
    'a device that the check booted is shut down, also when the check fails',
    () async {
      final _Result ok = await _run(_start, failures: 0);
      expect(ok.code, 0, reason: ok.out);
      expect(ok.shutdowns, ['dev']);
      final _Result bad = await _run(_start, failures: -1);
      expect(bad.code, isNot(0));
      expect(bad.shutdowns, ['dev']);
    },
  );

  test('a device that was on stays on', () async {
    final _Result ok = await _run(_start, failures: 0, bootedBefore: true);
    expect(ok.code, 0, reason: ok.out);
    expect(ok.shutdowns, isEmpty);
    final _Result bad = await _run(_start, failures: -1, bootedBefore: true);
    expect(bad.code, isNot(0));
    expect(bad.shutdowns, isEmpty);
  });

  // `uninstall` fails when the app is not there.
  test('an app that is installed is removed first', () async {
    final _Result r = await _run(
      'mkdir "\$work/app.app"; echo new > "\$work/app.app/app"\n'
      'simctl_install dev dev.test.app "\$work/app.app"\n'
      r'sed "s|$work|WORK|" "$work/installs"',
      failures: 0,
    );
    expect(r.code, 0, reason: r.out);
    expect(
      r.out,
      'simctl uninstall dev dev.test.app\nsimctl install dev WORK/app.app\n',
    );
  });

  test('a device that keeps a file of the app before is refused', () async {
    final _Result r = await _run(
      'mkdir "\$work/app.app" "\$work/on_device"\n'
      'echo new > "\$work/app.app/app"; echo old > "\$work/on_device/app"\n'
      'simctl_install dev dev.test.app "\$work/app.app"\n'
      'echo INSTALLED',
      failures: 0,
    );
    expect(r.code, isNot(0));
    expect(r.out, contains('/app.app/app and '));
    expect(r.out, contains('FAIL: the device does not hold the files of '));
    expect(r.out, isNot(contains('INSTALLED')));
  });

  test(
    'the log is read from the launch, also when the launch is retried',
    () async {
      final _Result r = await _run(_log, failures: 2);
      expect(r.code, 0, reason: r.out);
      expect(r.out, contains('FOUND'));
      expect(r.out, contains('log query 1 (since '));
    },
  );

  // simctl can say "No such process" of an app that it did start: the next try finds it running, and what the
  // app wrote once at its start is older than that try.
  test('a line of an app that a failed try started counts', () async {
    final _Result r = await _run(
      _log,
      failures: 1,
      logLine: 'first',
      delay: 2,
    );
    expect(r.code, 0, reason: r.out);
    expect(r.launches, 2);
    expect(r.out, contains('FOUND'));
  });

  // A busy host: Firebase's line came 44 s after the launch, and once not in 150 s.
  test(
    'a line that comes late is waited for, and the wait ends with it',
    () async {
      final _Result r = await _run(_log, failures: 0, lineAtQuery: 12);
      expect(r.code, 0, reason: r.out);
      expect(r.out, contains('FOUND'));
      expect(r.out, contains('log query 12 (since '));
      expect(r.out, isNot(contains('log query 13')));
    },
  );

  test(
    'without the line the deadline ends the wait, and the message says what it saw',
    () async {
      for (final failures in [0, 2]) {
        // A line from before the launch does not count.
        final _Result r = await _run(
          _log,
          failures: failures,
          logLine: 'old',
          deadline: 2,
        );
        expect(r.code, isNot(0));
        expect(r.out, isNot(contains('FOUND')));
        expect(
          r.out,
          matches(
            r"FAIL: no log line with '\[FirebaseCore\]' [2-9] s after the launch at \S+ \S+ "
            r'\(\d+ queries, deadline 2 s\); the app \(pid \d+\) was running and had logged 1 lines',
          ),
        );
        expect(r.out, contains('other line'));
      }
    },
  );

  // e2e/ios_mixed is an app of the same name, with FirebaseCore, on the same device.
  test('a line that another process wrote does not count', () async {
    final _Result r = await _run(
      _log,
      failures: 0,
      logLine: 'foreign',
      deadline: 1,
    );
    expect(r.code, isNot(0));
    expect(r.out, isNot(contains('FOUND')));
    expect(r.out, contains("FAIL: no log line with '[FirebaseCore]'"));
  });

  test('a query that hangs is stopped, and the next one is asked', () async {
    final _Result r = await _run(
      _log,
      failures: 0,
      hangsAtQuery: 1,
      lineAtQuery: 2,
    );
    expect(r.code, 0, reason: r.out);
    expect(r.out, contains('a log query was stopped after 1 s'));
    expect(r.out, contains('log query 2 (since '));
    expect(r.out, contains('FOUND'));
  });

  // A slow start: the line is there when the settle time since the launch is over, and the app goes after it. The
  // time counts from the line.
  test(
    'an app that goes after its line, within the settle time, is refused',
    () async {
      final _Result r = await _run(
        '$_log\n'
        r'(sleep 1; kill "$simctl_app_pid") &'
        '\nsimctl_check_running dev.test.app\n'
        'echo STARTED',
        failures: 0,
        lineAtQuery: 2,
        logDelay: 3,
        settle: 3,
      );
      expect(r.code, isNot(0));
      expect(r.out, contains('FOUND'));
      expect(
        r.out,
        matches(
          r'FAIL: dev\.test\.app \(pid \d+\) is not running \d+ s after its launch',
        ),
      );
      expect(r.out, isNot(contains('STARTED')));
    },
  );

  test(
    'an app that goes while the check waits ends the wait at once',
    () async {
      final _Result r = await _run(
        _log,
        failures: 0,
        lineAtQuery: 1000000,
        diesAtQuery: 3,
      );
      expect(r.code, isNot(0));
      expect(
        r.out,
        matches(
          r'FAIL: no log line .* deadline 20 s\); the app \(pid \d+\) was gone',
        ),
      );
    },
  );
}
