// A package in the `deps` of a `dart_build_runner` target that its
// `pubspec.yaml` does not name is not part of the build, as in a stock one.
// An edit in it must not fail a worker that keeps the build state, and the
// worker must answer as a run without a worker does.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  late _Package package;

  setUp(() => package = _Package.create());
  tearDown(() => package.delete());

  test('an edit in a dependency the pubspec does not name keeps the worker '
      'building', () async {
    package
      ..write('model/lib/item.dart', _model('int'))
      ..write('extra/lib/extra.dart', _extra('first', 'on'));
    final worker = await package.startWorker();
    addTearDown(worker.close);

    final first = await worker.build();
    expect(first.exitCode, 0, reason: first.log);
    expect(first.generated, contains("count: (json['count'] as num).toInt()"));
    for (final text in ['second', 'third', 'fourth']) {
      package.write('extra/lib/extra.dart', _extra(text, 'on'));
      final next = await worker.build();
      expect(next.exitCode, 0, reason: next.log);
      expect(next.generated, first.generated);
    }

    // The build state is still good for an edit that counts.
    package
      ..write('extra/lib/extra.dart', _extra('fifth', 'on'))
      ..write('model/lib/item.dart', _model('String'));
    final edited = await worker.build();
    expect(edited.exitCode, 0, reason: edited.log);
    expect(edited.generated, contains("count: json['count'] as String"));
    expect(edited.generated, package.buildWithoutWorker().generated);
  });

  test('a source that imports such a dependency gets the same answer with '
      'and without a worker', () async {
    package.write('model/lib/item.dart', _model('int', useExtra: true));
    final worker = await package.startWorker();
    addTearDown(worker.close);

    for (final value in ['on', 'off', 'standby']) {
      package.write('extra/lib/extra.dart', _extra('text', value));
      final answer = await worker.build();
      final fresh = package.buildWithoutWorker();
      expect(fresh.exitCode, 0, reason: fresh.log);
      expect(answer.exitCode, 0, reason: answer.log);
      expect(answer.generated, fresh.generated);
    }
  });
}

String _model(String type, {bool useExtra = false}) =>
    '''
import 'package:json_annotation/json_annotation.dart';
${useExtra ? "import 'package:extra/extra.dart';" : ''}

part 'item.g.dart';

@JsonSerializable()
class Item {
  Item({required this.count});
  final $type count;
  ${useExtra ? 'Power? power() => null;' : ''}
}
''';

String _extra(String text, String value) =>
    '''
String label() => '$text';

enum Power { $value }
''';

/// What one request wrote and answered.
typedef _Answer = ({int exitCode, String log, String? generated});

/// The package `model`, with `extra` beside it, in a temporary directory.
class _Package {
  _Package._(this.root, this._runfiles);

  factory _Package.create() {
    final package = _Package._(
      Directory.systemTemp.createTempSync('undeclared_dep'),
      Runfiles.create(),
    );
    package.write('model/pubspec.yaml', '''
name: model
environment:
  sdk: ^3.13.0
dependencies:
  json_annotation: ^4.12.0
dev_dependencies:
  json_serializable: ^6.15.2
''');
    return package;
  }

  final Directory root;
  final Runfiles _runfiles;

  void write(String path, String text) => File('${root.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  void delete() => root.deleteSync(recursive: true);

  /// The files an environment variable of the target lists.
  List<String> _runfilesOf(String variable) => [
    for (final path in Platform.environment[variable]!.split(' '))
      File(_runfiles.rlocation(path)).absolute.path,
  ];

  String _runfile(String variable) => _runfilesOf(variable).single;

  String get _runner => _runfile('RUNNER');

  late final List<String> _jsonAnnotation = _runfilesOf('JSON_ANNOTATION');

  /// The directory of the package `json_annotation`, above its `lib`.
  late final String _jsonAnnotationRoot = File(
    _jsonAnnotation.singleWhere(
      (path) => path.endsWith('json_annotation.dart'),
    ),
  ).parent.parent.path;

  late final List<String> _inputs = [
    for (final path in [
      'model/pubspec.yaml',
      'model/lib/item.dart',
      'extra/lib/extra.dart',
    ])
      '${root.path}/$path',
    ..._jsonAnnotation,
  ];

  File get _output => File('${root.path}/out/item.g.dart');

  List<String> get _arguments => [
    ...['--target', '//model:gen'],
    ...['--pubspec', '${root.path}/model/pubspec.yaml'],
    ...['--bin-dir', '${root.path}/bin'],
    ...['--package-graph', _runfile('PACKAGE_GRAPH')],
    ...['--sdk-summary', _runfile('SDK_SUMMARY')],
    ...['--pkg', 'extra=${root.path}/extra=3.13'],
    ...['--pkg', 'json_annotation=$_jsonAnnotationRoot=3.9'],
    ...['--out', 'lib/item.g.dart=${_output.path}'],
    for (final input in _inputs) ...['--in', input],
  ];

  /// Reads the output and removes it, so the next build must write it again.
  _Answer _answer(int exitCode, String log) {
    final generated = _output.existsSync() ? _output.readAsStringSync() : null;
    if (generated != null) _output.deleteSync();
    return (exitCode: exitCode, log: log, generated: generated);
  }

  _Answer buildWithoutWorker() {
    final result = Process.runSync(
      _runner,
      _arguments,
      workingDirectory: root.path,
    );
    return _answer(result.exitCode, '${result.stdout}${result.stderr}');
  }

  Future<_Worker> startWorker() async {
    final process = await Process.start(_runner, [
      '--persistent_worker',
    ], workingDirectory: root.path);
    final errors = process.stderr.forEach(stderr.add);
    return _Worker(this, process, errors);
  }
}

/// A runner that serves Bazel's JSON worker protocol.
class _Worker {
  _Worker(this._package, this._process, this._errors);

  final _Package _package;
  final Process _process;
  final Future<void> _errors;
  late final StreamIterator<String> _answers = StreamIterator(
    _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );

  Future<_Answer> build() async {
    _process.stdin.writeln(
      json.encode({
        'arguments': _package._arguments,
        'inputs': [
          for (final input in _package._inputs)
            {
              'path': input,
              // Any text that changes with the file.
              'digest': base64.encode(File(input).readAsBytesSync()),
            },
        ],
      }),
    );
    await _process.stdin.flush();
    if (!await _answers.moveNext()) {
      throw StateError('the worker ended with ${await _process.exitCode}');
    }
    final answer = json.decode(_answers.current) as Map<String, Object?>;
    return _package._answer(
      answer['exitCode']! as int,
      answer['output']! as String,
    );
  }

  Future<void> close() async {
    await _process.stdin.close();
    await _process.exitCode;
    await _errors;
  }
}
