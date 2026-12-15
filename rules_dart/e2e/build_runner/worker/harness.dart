/// Drives the runner of `dart_build_runner` over a few packages in a temporary
/// directory: over Bazel's JSON worker protocol, and without a worker.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// What one request answered and the file it generated.
typedef Answer = ({int exitCode, String log, String? generated});

/// The files of some packages. Each one a target is built for has a
/// `lib/item.dart` whose generated part is the target's output.
class Workspace {
  Workspace(this.dependencies, {required this.targetDeps})
    : root = Directory.systemTemp.createTempSync('build_runner_worker'),
      _runfiles = Runfiles.create();

  final Directory root;

  /// The packages a target reads beside its own and `json_annotation`.
  final List<String> dependencies;

  /// What the rule passes of the `deps` of the target and those below it.
  List<String> targetDeps;

  /// Packages of [dependencies] that a target does not depend on at all.
  final Map<String, Set<String>> withheld = {};

  /// The SDK summary the targets are built with, if not the runner's own.
  File? sdkSummary;

  final Runfiles _runfiles;
  final _files = <String, String>{};

  /// Every file of the workspace: its path from [root], and its text.
  Map<String, String> get files => _files;

  void write(String path, String text) {
    _files[path] = text;
    File('${root.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  void remove(String path) {
    if (_files.remove(path) != null) File('${root.path}/$path').deleteSync();
  }

  /// Writes the `pubspec.yaml` of a package that generates JSON code.
  void writePubspec(String package, {List<String> dependencies = const []}) =>
      write('$package/pubspec.yaml', '''
name: $package
environment:
  sdk: ^3.13.0
dependencies:
  json_annotation: ^4.12.0
${[for (final name in dependencies) '  $name: any\n'].join()}dev_dependencies:
  json_serializable: ^6.15.2
''');

  /// Writes an SDK summary to [to] that also has a `dart:ui` with this [text].
  void writeSdkSummary(File to, String text) {
    final embedder = Directory('${root.path}/embedder')..createSync();
    File('${embedder.path}/ui.dart').writeAsStringSync(text);
    final yaml = File('${embedder.path}/_embedder.yaml')
      ..writeAsStringSync('embedded_libs:\n  "dart:ui": "ui.dart"\n');
    final result = Process.runSync(_runner, [
      ...['--emit-sdk-summary', to.path],
      ...['--embedder', 'ui', '--embedder-yaml', yaml.path],
    ], workingDirectory: root.path);
    if (result.exitCode != 0) throw StateError('${result.stderr}');
  }

  void delete() => root.deleteSync(recursive: true);

  /// The files an environment variable of the test target lists.
  List<String> _runfilesOf(String variable) => [
    for (final path in Platform.environment[variable]!.split(' '))
      File(_runfiles.rlocation(path)).absolute.path,
  ];

  String _runfile(String variable) => _runfilesOf(variable).single;

  /// The runner's launcher: `RUNNER` names the target's one file, which for
  /// an AOT runner is the raw snapshot next to its launcher.
  String get _runner {
    final runner = _runfile('RUNNER');
    return runner.endsWith('.aot')
        ? '${runner.substring(0, runner.length - 4)}.sh'
        : runner;
  }

  late final List<String> _jsonAnnotation = _runfilesOf('JSON_ANNOTATION');

  /// The directory of the package `json_annotation`, above its `lib`.
  late final String _jsonAnnotationRoot = File(
    _jsonAnnotation.singleWhere(
      (path) => path.endsWith('json_annotation.dart'),
    ),
  ).parent.parent.path;

  List<String> _dependenciesOf(String package) => [
    for (final name in dependencies)
      if (!(withheld[package]?.contains(name) ?? false)) name,
  ];

  String get _sdkSummary => sdkSummary?.path ?? _runfile('SDK_SUMMARY');

  List<String> _inputs(String package) => [
    for (final path in _files.keys)
      if ([
        package,
        ..._dependenciesOf(package),
      ].contains(path.split('/').first))
        '${root.path}/$path',
    ..._jsonAnnotation,
  ];

  File _output(String package) => File('${root.path}/out/$package.g.dart');

  List<String> _arguments(String package) => [
    '--timings',
    ...['--target', '//$package:gen'],
    ...['--pubspec', '${root.path}/$package/pubspec.yaml'],
    ...['--bin-dir', '${root.path}/bin'],
    ...['--package-graph', _runfile('PACKAGE_GRAPH')],
    ...['--sdk-summary', _sdkSummary],
    for (final name in _dependenciesOf(package)) ...[
      '--pkg',
      '$name=${root.path}/$name=3.13',
    ],
    ...['--pkg', 'json_annotation=$_jsonAnnotationRoot=3.9'],
    for (final dep in targetDeps) ...['--dep', dep],
    ...['--out', 'lib/item.g.dart=${_output(package).path}'],
    for (final input in _inputs(package)) ...['--in', input],
  ];

  /// Reads the output and removes it, so the next build must write it again.
  Answer _answer(String package, int exitCode, String log) {
    final output = _output(package);
    final generated = output.existsSync() ? output.readAsStringSync() : null;
    if (generated != null) output.deleteSync();
    return (exitCode: exitCode, log: log, generated: generated);
  }

  Answer buildWithoutWorker([String package = 'model']) {
    final result = Process.runSync(
      _runner,
      _arguments(package),
      workingDirectory: root.path,
    );
    return _answer(
      package,
      result.exitCode,
      '${result.stdout}${result.stderr}',
    );
  }

  Future<Worker> startWorker() async {
    final process = await Process.start(_runner, [
      '--persistent_worker',
    ], workingDirectory: root.path);
    return Worker._(this, process, process.stderr.forEach(stderr.add));
  }
}

/// A runner that serves Bazel's JSON worker protocol.
class Worker {
  Worker._(this._workspace, this._process, this._errors);

  final Workspace _workspace;
  final Process _process;
  final Future<void> _errors;
  late final StreamIterator<String> _answers = StreamIterator(
    _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );

  Future<Answer> build([String package = 'model']) async {
    _process.stdin.writeln(
      json.encode({
        'arguments': _workspace._arguments(package),
        'inputs': [
          for (final input in [
            ..._workspace._inputs(package),
            _workspace._sdkSummary,
          ])
            {'path': input, 'digest': _digest(File(input))},
        ],
      }),
    );
    await _process.stdin.flush();
    if (!await _answers.moveNext()) {
      throw StateError('the worker ended with ${await _process.exitCode}');
    }
    final answer = json.decode(_answers.current) as Map<String, Object?>;
    return _workspace._answer(
      package,
      answer['exitCode']! as int,
      answer['output']! as String,
    );
  }

  /// Any text that changes with the content of [file].
  static String _digest(File file) {
    var hash = 0;
    for (final byte in file.readAsBytesSync()) {
      hash = (hash * 31 + byte) & 0xffffffffffff;
    }
    return '$hash';
  }

  Future<void> close() async {
    await _process.stdin.close();
    await _process.exitCode;
    await _errors;
  }
}
