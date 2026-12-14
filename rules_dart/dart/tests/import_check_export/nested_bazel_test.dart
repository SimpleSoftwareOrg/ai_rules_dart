import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'nested_bazel.dart';

/// Stands in for Bazel: `client` starts a `server` that shares its output and
/// writes the server's pid where Bazel does, then neither ends. `leak` starts
/// a process that shares its output and exits, without writing a pid.
const _fakeBazel = r'''
import 'dart:io';

Future<void> main(List<String> args) async {
  Future<Process> start() => Process.start(
    Platform.resolvedExecutable,
    [Platform.script.toFilePath(), 'server'],
    mode: ProcessStartMode.inheritStdio,
  );
  switch (args) {
    case ['ok']:
      stdout.write('out');
      stderr.write('err');
      exitCode = 7;
      return;
    case ['leak']:
      stdout.writeln('pid ${(await start()).pid}');
      await stdout.flush();
      exit(0);
    case ['client', final pidFile]:
      File(pidFile).writeAsStringSync('${(await start()).pid}');
      stdout.writeln('client on stdout');
      stderr.writeln('client on stderr');
  }
  // As good as for ever, but not left behind for ever if the test fails.
  await Future<void>.delayed(const Duration(minutes: 5));
}
''';

void main() {
  late Directory scratch;
  late String outputBase;
  late String script;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('nested_bazel_');
    addTearDown(() => scratch.deleteSync(recursive: true));
    outputBase = p.join(scratch.path, 'ob');
    Directory(p.join(outputBase, 'server', 'thread_dumps'))
        .createSync(recursive: true);
    script = p.join(scratch.path, 'fake_bazel.dart');
    File(script).writeAsStringSync(_fakeBazel);
  });

  Future<ProcessResult> run(List<String> args, Duration limit) =>
      runNestedBazel(
        Platform.resolvedExecutable,
        [script, ...args],
        outputBase: outputBase,
        limit: limit,
      );

  Future<String> hang(List<String> args) async {
    try {
      // Long enough for two Dart VMs to start on a busy runner.
      await run(args, const Duration(seconds: 20));
    } on NestedBazelHang catch (e) {
      return '$e';
    }
    fail('$args ended');
  }

  test('a limit ends in time for the report', () {
    Duration limit(int elapsed) => limitBefore(
      const Duration(seconds: 780),
      const Duration(seconds: 600),
      elapsed: Duration(seconds: elapsed),
    );
    expect(limit(100), const Duration(seconds: 600));
    expect(limit(490), const Duration(seconds: 290));
    expect(() => limit(775), throwsStateError);
  });

  test('a command that ends gives its exit code and output', () async {
    final ProcessResult result = await run(['ok'], const Duration(minutes: 1));
    expect(result.exitCode, 7);
    expect(result.stdout, 'out');
    expect(result.stderr, 'err');
  });

  test('a command that never ends is reported and killed', () async {
    File(p.join(outputBase, 'server', 'thread_dumps', 'thread_dump.1.txt'))
        .writeAsStringSync('the thread dump');
    File(p.join(outputBase, 'server', 'jvm.out'))
        .writeAsStringSync('the jvm output');
    File(
      p.join(outputBase, 'java.log.host.user.log.java.1'),
    ).writeAsStringSync([for (var i = 1; i <= 150; i++) 'line $i'].join('\n'));
    final String pidFile = p.join(outputBase, 'server', 'server.pid.txt');

    final String report = await hang(['client', pidFile]);

    expect(report, contains('not done after 20 s: the client was still'));
    expect(report, contains('fake_bazel.dart client'));
    expect(report, contains('client on stdout'));
    expect(report, contains('client on stderr'));
    expect(report, contains('the thread dump'));
    expect(report, contains('the jvm output'));
    final List<String> lines = const LineSplitter().convert(report);
    expect(lines, isNot(contains('line 50')));
    expect(lines, containsAll(<String>['line 51', 'line 150']));
    final int server = int.parse(
      RegExp(r'the server \(pid (\d+)\)').firstMatch(report)!.group(1)!,
    );
    expect(await isRunning(server), false);
    // The next client would try to kill the server this file names.
    expect(File(pidFile).existsSync(), false);
  });

  test('output held open by an unknown process is not waited for', () async {
    final String report = await hang(['leak']);
    final int leaked = int.parse(
      RegExp(r'^pid (\d+)$', multiLine: true).firstMatch(report)!.group(1)!,
    );
    addTearDown(() => Process.killPid(leaked, ProcessSignal.sigkill));
    expect(report, contains('the client had exited with 0'));
    expect(report, contains('thread dump by the server: none'));
  });
}
