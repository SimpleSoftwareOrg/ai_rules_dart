import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

/// Stands in for a compiled test `main` under `test_runner_test.dart`.
///
/// - `stream`: announces itself on stdout and stderr, then echoes one line of
///   stdin. The driver sends that line only once it has seen both
///   announcements, so the echo proves they arrived while this was running.
/// - `env-probe`: prints its whole environment, one `KEY=VALUE` line per
///   variable, so the driver can check which variables the launcher passed
///   through to the program it started.
/// - `vm-flags-probe`: prints `vm-flags:<json>` of
///   `Platform.executableArguments`, so the driver can check which VM flags
///   the launcher passed.
/// - `leak <release>`: starts a copy of itself in `linger` mode that shares
///   this process's stdio, then exits without waiting for it.
/// - `linger <release>`: holds that stdio open until `<release>` exists.
/// - `args-probe <arg>...`: prints each argument after the mode on its own
///   `arg:<value>` line, then exits 3 if any of them is a
///   `--test-randomize-ordering-seed=...` option: the launcher must take that
///   option out before a plain `main` sees it.
/// - `suite <arg>...`: only where `:test_runner_suite_fixture` compiles this
///   file as a `package:test` suite, so that the runner calls this with the
///   launcher's arguments. Declares [_suiteCases] cases named `case <n>`, whose
///   order the driver reads from the launcher's JUnit report, and one that
///   writes `suite-args:<json>` of the arguments it was given to stdout and
///   fails if a `--test-randomize-ordering-seed=...` option is among them.
///   `--exit=<code>` adds a case that calls `exit` and one after it. `--empty`
///   declares no case at all. `--skipped` adds a skipped case, `--flaky` one
///   that passes on its retry, and `--fail-then-zero` one that fails and leaves
///   an isolate behind that keeps setting the process's `exitCode` to 0.
///   `--zero` leaves that isolate behind before any case is declared, and
///   `--terminate` then sends the process SIGTERM, so that the cases come too
///   late. `--wipe-tmp` empties `TEST_TMPDIR` before the first case.
Future<void> main(List<String> args) async {
  switch (args) {
    case ['stream']:
      stdout.writeln('stdout-ready');
      stderr.writeln('stderr-ready');
      final String line = await stdin
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first;
      stdout.writeln('echo:$line');
    case ['leak', final release]:
      await Process.start(Platform.resolvedExecutable, [
        Platform.script.toFilePath(),
        'linger',
        release,
      ], mode: ProcessStartMode.inheritStdio);
      exit(0);
    case ['linger', final release]:
      while (!File(release).existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    case ['read-cwd', final relPath]:
      stdout.writeln(File(relPath).readAsStringSync().trim());
    case ['env-probe']:
      for (final MapEntry<String, String> entry
          in Platform.environment.entries) {
        stdout.writeln('${entry.key}=${entry.value}');
      }
    case ['vm-flags-probe']:
      stdout.writeln('vm-flags:${jsonEncode(Platform.executableArguments)}');
    case ['resolved-executable-probe']:
      stdout.writeln('resolved:${Platform.resolvedExecutable}');
    case ['args-probe', ...final rest]:
      for (final arg in rest) {
        stdout.writeln('arg:$arg');
      }
      if (rest.any(_isSeedOption)) exit(3);
    case ['isolate-run']:
      final int value = await Isolate.run(() => _isolatedValue(21));
      stdout.writeln('isolated:$value');
    case ['suite', ...]:
      if (args.contains('--zero')) {
        await _endWithZero();
      }
      if (args.contains('--terminate')) {
        Process.killPid(pid);
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      _declareSuite(args);
    default:
      stderr.writeln(
        'usage: stream | leak <release> | linger <release> | read-cwd <path> '
        '| env-probe | vm-flags-probe | resolved-executable-probe '
        '| args-probe <arg>... | isolate-run '
        '| suite <arg>...',
      );
      exit(2);
  }
}

/// Exercised inside `Isolate.run` so coverage tests verify child-isolate hits.
int _isolatedValue(int x) => x * 2;

/// Deletes everything in `TEST_TMPDIR`, as a test that cleans up after itself
/// may: the launcher's own files are there too.
void _emptyTestTmpdir() {
  final tmp = Directory(Platform.environment['TEST_TMPDIR']!);
  for (final FileSystemEntity entry in tmp.listSync()) {
    try {
      entry.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows keeps the files that are open.
    }
  }
}

/// Makes the process end with 0, whatever `exitCode` is by then.
///
/// An isolate of its own holds a native finalizer, which the VM runs when it
/// shuts the isolate down: after the runner has set its exit code and its
/// isolate has ended. Setting `exitCode` from another isolate instead races
/// with the end of the process.
Future<void> _endWithZero() async {
  final ready = ReceivePort();
  await Isolate.spawn(_holdFinalizer, ready.sendPort);
  await ready.first;
}

final class _Kept implements Finalizable {}

final List<Object> _kept = [];

void _holdFinalizer(SendPort ready) {
  final kept = _Kept();
  final finalizer = NativeFinalizer(
    Platform.isWindows
        ? DynamicLibrary.open('kernel32.dll').lookup('ExitProcess')
        : DynamicLibrary.process().lookup('_exit'),
  )..attach(kept, nullptr);
  // The open port keeps the isolate until the process ends.
  _kept.addAll([kept, finalizer, ReceivePort()]);
  ready.send(null);
}

/// How many ordering cases `suite` declares: enough that a shuffled order is
/// all but never the declared one by chance.
const _suiteCases = 8;

/// Makes `suite` declare a case that calls `exit` with the code that follows.
const _exitFlag = '--exit=';

/// Whether [arg] is the seed option meant for `package:test`'s runner.
bool _isSeedOption(String arg) =>
    arg.startsWith('--test-randomize-ordering-seed=');

/// Declares the `suite` mode's cases (see [main]).
void _declareSuite(List<String> args) {
  if (args.contains('--empty')) return;
  if (args.contains('--wipe-tmp')) setUpAll(_emptyTestTmpdir);
  if (args.contains('--skipped')) {
    test('is skipped', () => fail('ran'), skip: true);
  }
  if (args.contains('--flaky')) {
    var attempts = 0;
    test('passes on its retry', () => expect(++attempts, 2), retry: 1);
  }
  if (args.contains('--fail-then-zero')) {
    test('fails and leaves an isolate behind', () async {
      await _endWithZero();
      fail('expected');
    });
  }
  final seen = <int>{};
  for (var i = 0; i < _suiteCases; i++) {
    test('case $i', () {
      expect(seen.add(i), isTrue);
    });
  }
  test('sees the launcher arguments without the seed', () {
    stdout.writeln('suite-args:${jsonEncode(args)}');
    expect(args.where(_isSeedOption), isEmpty);
  });
  test('collects coverage across Isolate.run', () async {
    expect(await Isolate.run(() => _isolatedValue(21)), 42);
  });
  // Declared only when asked for, and last: the run ends inside it.
  for (final arg in args) {
    if (arg.startsWith(_exitFlag)) {
      test('calls exit', () {
        exit(int.parse(arg.substring(_exitFlag.length)));
      });
      test('is never run', () => fail('ran after exit'));
    }
  }
}
