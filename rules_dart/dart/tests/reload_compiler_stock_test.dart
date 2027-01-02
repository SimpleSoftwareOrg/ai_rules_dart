// The reload compiler built without its patches is the frontend server that the
// SDK ships: in a session of edits both give the same answers and write the
// same bytes. So what the patched one does differently comes from the patch,
// and not from how it is built.
//
// The patched one is built in the same way, and has to agree with the SDK's for
// a first compile. Its edits are compared elsewhere, by what the kernels mean.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const _program = {
  'pkg/app/lib/main.dart': r'''
import 'package:app/shape.dart';
import 'src/names.dart';
part 'src/part.dart';
const answer = bool.fromEnvironment('dart.vm.product') ? 41 : 42;
void main() {
  for (final shape in <Shape>[Square(2), Circle(1)]) {
    print('${nameOf(shape)} ${shape.area} $answer ${twice(3)}');
  }
}
''',
  'pkg/app/lib/src/part.dart': '''
part of '../main.dart';
int twice(int n) => n * 2;
''',
  'pkg/app/lib/src/names.dart': r'''
import 'package:app/shape.dart';
String nameOf(Shape shape) => switch (shape) {
  Square(:final side) => 'square of $side',
  Circle() => 'circle',
};
''',
  'pkg/app/lib/shape.dart': '''
mixin Named { String get name => runtimeType.toString(); }
sealed class Shape with Named { const Shape(); num get area; }
class Square extends Shape {
  const Square(this.side);
  final int side;
  num get area => side * side;
}
class Circle extends Shape {
  const Circle(this.radius);
  final int radius;
  num get area => radius * radius * 3.14;
}
''',
  'pkg/app/.dart_tool/package_config.json': '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.13"}
]}
''',
};

/// The edits of the session: a file, and what of it is replaced by what.
const _edits = [
  ('pkg/app/lib/shape.dart', 'side * side;', 'side * side + 1;'),
  ('pkg/app/lib/src/part.dart', 'n * 2', 'n + n'),
  (
    'pkg/app/lib/shape.dart',
    'num get area => radius',
    'int get id => 7;\n  num get area => radius',
  ),
  ('pkg/app/lib/src/names.dart', "'circle'", r"'circle $missing'"),
  (
    'pkg/app/lib/src/names.dart',
    r"'circle $missing'",
    r"'circle ${(shape as Circle).id}'",
  ),
];

/// What a compiler answered and wrote for one request.
typedef _Answer = ({List<String> lines, Uint8List kernel});

late Directory _ws;
late String _sdk;
late String _dartaotruntime;

/// A compiler that serves one session, over its standard input and output.
class _Session {
  _Session._(this._process)
    : _lines = StreamIterator(
        _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );

  static Future<_Session> start(String snapshot) async {
    final Process process = await Process.start(_dartaotruntime, [
      snapshot,
      '--sdk-root=$_sdk/lib/_internal/',
      '--platform=vm_platform_strong.dill',
      '--target=vm',
      '--incremental',
      '--packages=pkg/app/.dart_tool/package_config.json',
      '--output-dill=app.dill',
    ], workingDirectory: _ws.path);
    process.stderr.listen(stderr.add);
    return _Session._(process);
  }

  final Process _process;
  final StreamIterator<String> _lines;

  Future<_Answer> ask(String request) async {
    _process.stdin.writeln(request);
    String? key;
    final lines = <String>[];
    while (await _lines.moveNext()) {
      final String line = _lines.current;
      if (key == null) {
        if (line.startsWith('result ')) key = line.substring(7);
      } else if (line.startsWith('$key ')) {
        // `<key> <output> <errors>`: the key is random.
        final String rest = line.substring(key.length + 1);
        lines.add(rest.substring(rest.lastIndexOf(' ') + 1));
        final String path = rest.substring(0, rest.lastIndexOf(' '));
        final file = File('${_ws.path}/$path');
        final Uint8List kernel = file.readAsBytesSync();
        file.deleteSync();
        return (lines: lines, kernel: kernel);
      } else if (line != key) {
        lines.add(line);
      }
    }
    fail('The compiler ended with ${await _process.exitCode} at: $request');
  }

  void tell(String request) => _process.stdin.writeln(request);

  /// Takes the last edit back. The answer is `result <key>` and `<key>`.
  Future<void> reject() async {
    tell('reject');
    for (var i = 0; i < 2; i++) {
      if (!await _lines.moveNext()) fail('The compiler ended at a reject.');
    }
  }

  Future<int> quit() async {
    tell('quit');
    while (await _lines.moveNext()) {}
    return await _process.exitCode;
  }
}

void _writeProgram() => _program.forEach(
  (path, text) => File('${_ws.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text),
);

/// Runs the whole session of [snapshot] and returns every answer.
Future<List<_Answer>> _run(String snapshot, {bool edits = true}) async {
  _writeProgram();
  final _Session session = await _Session.start(snapshot);
  const main = 'package:app/main.dart';
  final answers = <_Answer>[await session.ask('compile $main')];
  session.tell('accept');
  for (final (path, from, to) in edits ? _edits : _edits.take(0)) {
    final file = File('${_ws.path}/$path');
    final String text = file.readAsStringSync();
    expect(text, contains(from));
    file.writeAsStringSync(text.replaceFirst(from, to));
    final _Answer answer = await session.ask(
      'recompile $main abc\n'
      '${file.absolute.uri}\n'
      'abc',
    );
    answers.add(answer);
    if (answer.lines.last == '0') {
      session.tell('accept');
    } else {
      await session.reject();
    }
  }
  session.tell('reset');
  answers.add(await session.ask('recompile $main abc\nabc'));
  expect(await session.quit(), 0);
  return answers;
}

void _same(List<_Answer> actual, List<_Answer> expected) {
  expect(actual, hasLength(expected.length));
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i].lines, expected[i].lines, reason: 'answer $i');
    // Not `equals`, which prints both files when they differ.
    final same =
        base64.encode(actual[i].kernel) == base64.encode(expected[i].kernel);
    expect(same, isTrue, reason: 'the kernel of answer $i differs');
  }
}

void main(List<String> args) {
  final runfiles = Runfiles.create();
  // See `//dart/private:reload_compiler_program.bzl`.
  final List<Map<String, String>> programs = [
    for (final arg in args)
      (jsonDecode(
        File(runfiles.rlocation(arg)).readAsStringSync(),
      ) as Map<String, dynamic>).map(
        (key, value) => MapEntry(
          key,
          File(runfiles.rlocation(value as String)).absolute.path,
        ),
      ),
  ];
  final String stock = programs[0]['program']!;
  final String patched = programs[1]['program']!;
  final String shipped = programs[0]['frontend_server']!;

  setUpAll(() {
    // The compiler names files by its working directory, which has no links; on
    // macOS the temporary folder is behind one, and no edit would be seen.
    _ws = Directory(
      Directory.systemTemp
          .createTempSync('reload_compiler_stock_test.')
          .resolveSymbolicLinksSync(),
    );
    _sdk = File(programs[0]['dart']!).parent.parent.path;
    _dartaotruntime = programs[0]['dartaotruntime']!;
  });
  tearDownAll(() => _ws.deleteSync(recursive: true));

  // Without the patched files the front end reads the SDK's own, and nothing
  // fails. `NarrowReload` is the class that every patch calls.
  test('the patches are in the patched program, and only there', () {
    bool isPatched(String program) =>
        latin1.decode(File(program).readAsBytesSync()).contains('NarrowReload');
    expect(isPatched(patched), isTrue);
    expect(isPatched(stock), isFalse);
    expect(isPatched(shipped), isFalse);
  });

  test('without the patches it is the compiler of the SDK', () async {
    final List<_Answer> expected = await _run(shipped);
    // The session has an error and its cure, and edits that write a kernel.
    expect(expected.map((a) => a.lines.last), contains(isNot('0')));
    expect(expected.where((a) => a.kernel.isNotEmpty).length, greaterThan(4));
    _same(await _run(stock), expected);
  });

  test('with the patches it gives the same first compile', () async {
    _same(await _run(patched, edits: false), await _run(shipped, edits: false));
  });

  test('it compiles ahead of time as the compiler of the SDK does', () async {
    Future<Uint8List> compile(String snapshot) async {
      _writeProgram();
      final ProcessResult result = await Process.run(_dartaotruntime, [
        snapshot,
        '--sdk-root=$_sdk/lib/_internal/',
        '--platform=vm_platform_product.dill',
        '--target=vm',
        '--aot',
        '--tfa',
        '-Ddart.vm.product=true',
        '--packages=pkg/app/.dart_tool/package_config.json',
        '--output-dill=aot.dill',
        'package:app/main.dart',
      ], workingDirectory: _ws.path);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      return File('${_ws.path}/aot.dill').readAsBytesSync();
    }

    final Uint8List shippedKernel = await compile(shipped);
    final String expected = base64.encode(shippedKernel);
    expect(base64.encode(await compile(stock)) == expected, isTrue);
    expect(base64.encode(await compile(patched)) == expected, isTrue);
  });

  test('it compiles for the web as the compiler of the SDK does', () async {
    Future<Map<String, String>> compile(String snapshot) async {
      _writeProgram();
      final out = Directory('${_ws.path}/web')..createSync();
      final ProcessResult result = await Process.run(_dartaotruntime, [
        snapshot,
        '--sdk-root=$_sdk/lib/_internal/',
        '--platform=ddc_platform.dill',
        '--target=dartdevc',
        '--packages=pkg/app/.dart_tool/package_config.json',
        '--output-dill=web/app.dill',
        'package:app/main.dart',
      ], workingDirectory: _ws.path);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      final Map<String, String> files = {
        for (final file in out.listSync().whereType<File>())
          file.uri.pathSegments.last: base64.encode(file.readAsBytesSync()),
      };
      out.deleteSync(recursive: true);
      return files;
    }

    final Map<String, String> expected = await compile(shipped);
    expect(expected.keys, contains('app.dill.sources'));
    for (final compiler in [stock, patched]) {
      final Map<String, String> actual = await compile(compiler);
      expect(actual.keys.toSet(), expected.keys.toSet());
      for (final MapEntry(:key, :value) in expected.entries) {
        expect(actual[key] == value, isTrue, reason: '$key differs');
      }
    }
  });
}
