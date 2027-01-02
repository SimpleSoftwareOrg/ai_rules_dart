// The starter (`--bazel-reload-compiler=rules`) as the stock tool starts it: with `dart`, the
// arguments and the pipes of the compile server. Small Dart programs stand in for the compiler and
// for the stock tool. Each stand-in keeps a connection to this test, which closes when it ends.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/reload_compiler.dart';
import 'package:test/test.dart';

/// Says its name, its process and its arguments; then answers a line of input with the line,
/// writes to stderr what follows `err `, and ends with the code after `quit `. Ends with its input.
const String _compiler = r'''
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final Socket test = await Socket.connect('127.0.0.1', int.parse(args.last));
  test.writeln(jsonEncode(<Object?>[Platform.script.pathSegments.last, pid, args]));
  await for (final String line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.startsWith('quit ')) exit(int.parse(line.substring(5)));
    line.startsWith('err ') ? stderr.writeln(line.substring(4)) : stdout.writeln('got $line');
  }
  test.destroy();
}
''';

/// A stand-in that runs: what it says of itself, and its end.
typedef _Started = ({
  String name,
  int pid,
  List<String> args,
  Future<void> end,
});

/// Starts its arguments as the stock tool starts its compile server, and waits.
const String _tool = '''
import 'dart:io';

Future<void> main(List<String> args) async {
  final Process server = await Process.start(args.first, args.sublist(1));
  await server.exitCode;
}
''';

void main() {
  late Directory tmp;
  late ServerSocket listener;
  late StreamIterator<Socket> connections;
  final String dart = Platform.resolvedExecutable;

  void describe({required bool quiet}) =>
      File('${tmp.path}/starter.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'quiet': quiet,
          'runtime': dart,
          'compiler': '${tmp.path}/compiler.dart',
          'stock': '${tmp.path}/stock.dart',
        }),
      );

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('reload starter é');
    listener = await ServerSocket.bind('127.0.0.1', 0);
    connections = StreamIterator<Socket>(listener);
    for (final (String name, String source) in <(String, String)>[
      ('compiler.dart', _compiler),
      ('stock.dart', _compiler),
      ('tool.dart', _tool),
      ('starter.dart', starterSource),
    ]) {
      File('${tmp.path}/$name').writeAsStringSync(source);
    }
    describe(quiet: false);
  });
  tearDown(() async {
    await connections.cancel();
    tmp.deleteSync(recursive: true);
  });

  /// The stand-in that connects next: what it says of itself, and its end.
  Future<_Started> next() async {
    await connections.moveNext();
    final lines = StreamIterator<String>(
      connections.current
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter()),
    );
    await lines.moveNext();
    final said = jsonDecode(lines.current) as List<Object?>;
    return (
      name: said[0]! as String,
      pid: said[1]! as int,
      args: (said[2]! as List<Object?>).cast<String>(),
      // A process that is killed resets the connection on some systems.
      end: lines.moveNext().then((_) {}, onError: (Object _) {}),
    );
  }

  List<String> starter(List<String> args) => <String>[
    '${tmp.path}/starter.dart',
    ...args,
    '${listener.port}',
  ];

  test("arguments, pipes and the exit code are the compiler's", () async {
    const args = <String>['--target=flutter', '-DA=x y "z" é', ''];
    final Process p = await Process.start(dart, starter(args));
    final Future<String> out = p.stdout.transform(utf8.decoder).join();
    final Future<String> err = p.stderr.transform(utf8.decoder).join();
    final _Started c = await next();
    expect(c.name, 'compiler.dart');
    expect(c.args, <String>[...args, '${listener.port}']);
    expect(File('${tmp.path}/started').existsSync(), isTrue);
    p.stdin.writeln('compile x');
    p.stdin.writeln('err a warning');
    p.stdin.writeln('quit 42');
    await p.stdin.flush();
    expect(await p.exitCode, 42);
    expect((await out).trim(), 'got compile x');
    expect((await err).trim(), 'a warning');
  });

  test('the end of its input ends the compiler', () async {
    final Process p = await Process.start(dart, starter(<String>[]));
    unawaited(p.stdout.drain<void>());
    final _Started c = await next();
    await p.stdin.close();
    expect(await p.exitCode, 0);
    await c.end;
  });

  test(
    'the stock tool has the compiler itself as its child, so its signal ends it',
    () async {
      final Process p = await Process.start(dart, starter(<String>[]));
      final _Started c = await next();
      expect(c.pid, p.pid);
      p.kill();
      expect(await p.exitCode, -ProcessSignal.sigterm.signalNumber);
      await c.end;
    },
    // No `execv` there: the next test shows that the compiler ends with the tool.
    testOn: '!windows',
  );

  test('no compiler stays when the stock tool is killed', () async {
    final Process tool = await Process.start(dart, <String>[
      '${tmp.path}/tool.dart',
      dart,
      ...starter(<String>[]),
    ]);
    final _Started c = await next();
    tool.kill(ProcessSignal.sigkill);
    await tool.exitCode;
    await c.end;
  });

  test('for a web device, or when the compiler is gone, it starts the stock one and says why, when quiet only the second', () async {
    Future<String> said(List<String> args) async {
      final Process p = await Process.start(dart, starter(args));
      final Future<String> err = p.stderr.transform(utf8.decoder).join();
      final _Started c = await next();
      expect(c.name, 'stock.dart');
      expect(c.args, <String>[...args, '${listener.port}']);
      await p.stdin.close();
      expect(await p.exitCode, 0);
      expect(File('${tmp.path}/started').existsSync(), isFalse);
      return (await err).trim();
    }

    expect(
      await said(<String>['--target=dartdevc']),
      'flutter_dev: the stock compile server is used: the rules have none for a web device.',
    );
    describe(quiet: true);
    expect(await said(<String>['--target=dartdevc']), isEmpty);
    File('${tmp.path}/compiler.dart').deleteSync();
    expect(
      await said(<String>['--target=flutter']),
      'flutter_dev: the stock compile server is used: ${tmp.path}/compiler.dart is gone.',
    );
  });
}
