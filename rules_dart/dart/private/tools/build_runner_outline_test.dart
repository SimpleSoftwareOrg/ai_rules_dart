import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'build_runner_outline.dart';

void main() {
  group('stripDartBodies', () {
    test('body-only edits produce byte-identical outlines', () {
      const a = r'''
// @dart=3.13
import 'dart:async';

String label(int n) {
  final prefix = 'item';
  return '$prefix $n';
}

int arrow(int x) => x + 1;

Future<String> load() async {
  return 'v1';
}

Iterable<int> countSync() sync* {
  yield 1;
}

Stream<int> countAsync() async* {
  yield 2;
}

class Box {
  Box(this.value) : tag = 'a' {
    assert(value >= 0);
  }
  const Box.zero() : value = 0, tag = 'z';
  factory Box.make(int v) => Box(v);
  factory Box.redir(int v) = Box;

  final int value;
  final String tag;

  int get doubled => value * 2;
  set doubled(int v) {
    print(v);
  }
  int operator +(Box other) => value + other.value;
}
''';
      const b = r'''
// @dart=3.13
import 'dart:async';

String label(int n) {
  // comment inside body
  return 'completely different much longer string $n';
}

int arrow(int x) => x * 999 - 42;

Future<String> load() async {
  await Future<void>.delayed(Duration.zero);
  return 'v2';
}

Iterable<int> countSync() sync* {
  for (var i = 0; i < 10; i++) {
    yield i;
  }
}

Stream<int> countAsync() async* {
  yield* Stream.fromIterable([1, 2, 3]);
}

class Box {
  Box(this.value) : tag = 'a' {
    final local = () => value + 10;
    print(local());
  }
  const Box.zero() : value = 0, tag = 'z';
  factory Box.make(int v) {
    return Box(v + 1);
  }
  factory Box.redir(int v) = Box;

  final int value;
  final String tag;

  int get doubled {
    return value + value;
  }
  set doubled(int v) {
    final ignored = v + 1;
  }
  int operator +(Box other) {
    return value + other.value + 0;
  }
}
''';
      final String outA = stripDartBodies(a);
      final String outB = stripDartBodies(b);
      expect(outA, outB);
      expect(outA, contains('// @dart=3.13'));
      expect(outA, contains("const Box.zero() : value = 0, tag = 'z';"));
      expect(outA, contains('factory Box.redir(int v) = Box;'));
    });

    test('signature, annotation, const, and inferred var edits differ', () {
      const base = r'''
import 'package:meta/meta.dart';

const kVersion = 1;
final inferredFn = () => 42;

enum Mode {
  fast(1),
  slow(2);
  const Mode(this.code);
  final int code;
}

@immutable
class Model {
  const Model([this.name = 'a']);
  final String name;
  String greet(int n) => 'hi $n';
}
''';
      final String baseOutline = stripDartBodies(base);

      final String sigChanged = base.replaceFirst(
        'String greet(int n)',
        'int greet(int n)',
      );
      expect(stripDartBodies(sigChanged), isNot(baseOutline));

      final String constChanged = base.replaceFirst(
        'const kVersion = 1;',
        'const kVersion = 2;',
      );
      expect(stripDartBodies(constChanged), isNot(baseOutline));

      final String inferredChanged = base.replaceFirst(
        '() => 42',
        "() => 'str'",
      );
      expect(stripDartBodies(inferredChanged), isNot(baseOutline));

      final String enumChanged = base.replaceFirst('fast(1)', 'fast(9)');
      expect(stripDartBodies(enumChanged), isNot(baseOutline));

      final String defaultParamChanged = base.replaceFirst(
        "this.name = 'a'",
        "this.name = 'b'",
      );
      expect(stripDartBodies(defaultParamChanged), isNot(baseOutline));
    });

    test('preserves primary constructors and syntax-error files', () {
      const primary = '''
class Point(final int x, final int y) {
  this : assert(x >= 0) {
    print(x);
  }
}
''';
      const primaryEdited = '''
class Point(final int x, final int y) {
  this : assert(x >= 0) {
    final sum = x + y;
  }
}
''';
      expect(stripDartBodies(primary), stripDartBodies(primaryEdited));
      expect(stripDartBodies(primary), contains(': assert(x >= 0)'));

      const broken = 'class Broken { void f( ';
      expect(stripDartBodies(broken), broken);
    });
  });

  test(
    'CLI one-shot and persistent worker produce identical outlines',
    () async {
      final runfiles = Runfiles.create();
      final String toolPath = File(
        runfiles.rlocation(Platform.environment['OUTLINE_TOOL']!),
      ).absolute.path;
      final Directory tmp = Directory.systemTemp.createTempSync('outline_test');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final src = File('${tmp.path}/core.dart')
        ..writeAsStringSync("String label(int n) => 'item \$n';\n");
      final oneShotOut = File('${tmp.path}/one.dart');
      final workerOut = File('${tmp.path}/worker.dart');

      final ProcessResult res = Process.runSync(toolPath, [
        '--in',
        src.path,
        '--out',
        oneShotOut.path,
      ]);
      expect(res.exitCode, 0, reason: '${res.stderr}');

      final Process proc = await Process.start(toolPath, [
        '--persistent_worker',
      ]);
      final responses = WorkerFrames(proc.stdout);
      proc.stdin.add(
        _encodeRequest(['--in', src.path, '--out', workerOut.path], 1),
      );
      await proc.stdin.flush();
      final (int exitCode, String output, int reqId) = _decodeResponse(
        await responses.first,
      );
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      expect(reqId, 1);
      expect(exitCode, 0, reason: output);
      expect(workerOut.readAsStringSync(), oneShotOut.readAsStringSync());
      expect(oneShotOut.readAsStringSync(), isNot(contains('item')));
    },
  );
}

Uint8List _encodeRequest(List<String> arguments, int requestId) {
  final body = WorkerWriter();
  for (final arg in arguments) {
    final Uint8List utf8Bytes = utf8.encode(arg);
    body
      ..varint((1 << 3) | 2)
      ..varint(utf8Bytes.length)
      ..raw(utf8Bytes);
  }
  body
    ..varint((3 << 3) | 0)
    ..varint(requestId);
  final Uint8List payload = body.takeBytes();
  final frame = WorkerWriter()
    ..varint(payload.length)
    ..raw(payload);
  return frame.takeBytes();
}

(int, String, int) _decodeResponse(Uint8List frame) {
  var exitCode = 0;
  var output = '';
  var requestId = 0;
  final r = WorkerReader(frame);
  while (!r.isDone) {
    final int tag = r.varint();
    switch (tag >> 3) {
      case 1:
        exitCode = r.varint();
      case 2:
        output = r.string();
      case 3:
        requestId = r.varint();
      default:
        r.skip(tag & 7);
    }
  }
  return (exitCode, output, requestId);
}
