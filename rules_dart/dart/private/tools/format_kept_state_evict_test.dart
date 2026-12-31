/// Runs the shared `KeptWorker` driver against `runFormatRequest` with a tiny
/// `FormatMemory(maxEntries: 2)` so eviction runs on every series.
///
/// The `DartFormat` binary constructs `FormatMemory()` with a fixed cap of
/// 50,000 entries and no CLI flag, so eviction is verified in-process here.
library;

import 'dart:convert' show latin1;
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart' show Answer, Replay;
import 'package:test/test.dart';

import 'format_memory.dart';
import 'format_runner.dart';
import 'lib/worker_timing.dart';

const _pkg = 'dart/tests/kept_state/fmt_evict';
const _out = 'bazel-out/cfg/bin/kept_state_evict';
const _layoutPath = '$_out/fmt.layout';
const _manifestPath = '$_out/fmt.format_manifest';
const _stampPath = '$_out/fmt.formatted';
const _projPath = '$_out/fmt.proj';
const _optionsPath = '$_pkg/analysis_options.yaml';
const _fileNames = ['a.dart', 'b.dart', 'c.dart', 'd.dart'];

String _filePath(String name) => '$_pkg/lib/$name';

enum _FileState { clean, unformatted, mediumLine }

enum _Edit { clean, unformatted, pageWidth }

final class _EvictFormatEdits implements Edits {
  _EvictFormatEdits(
    this._seed, {
    required this.dartPath,
    required this.sdkVersion,
    this._steps = const [],
  }) {
    final random = Random(_seed);
    for (final String name in _fileNames) {
      _versions[name] = random.nextInt(3);
      _states[name] = _FileState.clean;
    }
    for (final (int seed, _Edit kind) in _steps) {
      _apply(Random(seed), kind);
    }
  }

  final int _seed;
  final String dartPath;
  final String sdkVersion;
  final List<(int, _Edit)> _steps;
  final Map<String, int> _versions = {};
  final Map<String, _FileState> _states = {};
  int _pageWidth = 80;
  _Edit _last = _Edit.clean;

  @override
  List<String> get edits => [
    for (var i = 0; i < 6; i++) _Edit.clean.name,
    _Edit.unformatted.name,
    _Edit.pageWidth.name,
  ];

  @override
  List<String> get requests => const ['format'];

  @override
  String get request => 'format';

  @override
  String get edit => _last.name;

  @override
  String what = 'start';

  String _source(String name) {
    final int v = _versions[name]!;
    return switch (_states[name]!) {
      _FileState.clean => 'final int value$v = $v;\n',
      _FileState.unformatted => 'final int   value$v  =   $v;\n',
      _FileState.mediumLine =>
        "final String text$v = 'value_${v}_${'x' * 20}';\n",
    };
  }

  String _layoutText() => [
    'name\t$_out/fmt',
    'sdk\t$sdkVersion',
    'named\t0',
    'pkg\tfmt_evict\t$_pkg\t3.11\t',
    for (final file in _fileNames)
      'file\t${_filePath(file)}\t${_filePath(file)}\t\t0',
    for (final file in _fileNames)
      'own\t${_filePath(file)}\t${_filePath(file)}',
    'file\t$_optionsPath\t$_optionsPath\t\t0',
    'options\t$_optionsPath\t$_optionsPath',
  ].join('\n');

  String _manifestText() =>
      '${[for (final file in _fileNames) 'src/${_filePath(file)}'].join('\n')}'
      '\n';

  @override
  Request get now => (
    arguments: [
      '--dart',
      dartPath,
      '--sdk-version',
      sdkVersion,
      '--layout',
      _layoutPath,
      '--project',
      _projPath,
      '--manifest',
      _manifestPath,
      '--stamp',
      _stampPath,
      '--language-version',
      '3.11',
    ],
    files: {
      for (final file in _fileNames) _filePath(file): _source(file),
      _optionsPath: 'formatter:\n  page_width: $_pageWidth\n',
      _layoutPath: _layoutText(),
      _manifestPath: _manifestText(),
    },
    outputs: const {_stampPath: false},
    unusedInputs: null,
  );

  @override
  _EvictFormatEdits step(Random random, String kind) => _EvictFormatEdits(
    _seed,
    dartPath: dartPath,
    sdkVersion: sdkVersion,
    steps: [..._steps, (random.nextInt(1 << 32), _Edit.values.byName(kind))],
  );

  void _apply(Random random, _Edit kind) {
    _last = kind;
    final String name = _fileNames[random.nextInt(_fileNames.length)];
    for (final String file in _fileNames) {
      _states[file] = _FileState.clean;
    }
    switch (kind) {
      case _Edit.clean:
        _versions[name] = (_versions[name]! + 1 + random.nextInt(3)) % 10;
        what = '$name clean v${_versions[name]}';
      case _Edit.unformatted:
        _states[name] = _FileState.unformatted;
        what = '$name unformatted';
      case _Edit.pageWidth:
        _pageWidth = _pageWidth == 80 ? 40 : 80;
        if (_pageWidth == 40) _states['a.dart'] = _FileState.mediumLine;
        what = 'page_width=$_pageWidth';
    }
  }
}

final class _CountingMemory {
  _CountingMemory(this.maxEntries)
    : inner = FormatMemory(maxEntries: maxEntries);

  final int maxEntries;
  FormatMemory inner;
  int evicted = 0;

  void reset() => inner = FormatMemory(maxEntries: maxEntries);
}

final class _InProcessFormatWorker implements KeptWorker {
  _InProcessFormatWorker(this._root, this._memory);

  final Directory _root;
  final _CountingMemory _memory;
  static final RegExp _elapsed = RegExp(r'in [\d.]+ seconds');

  @override
  int served = 0;

  Future<Answer> _run(
    Request request,
    Request seen,
    FormatMemory? memory,
  ) async {
    final Directory prev = Directory.current;
    Directory.current = _root;
    try {
      request.files.forEach((path, text) {
        File('${_root.path}/$path')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(text, encoding: latin1);
      });
      final stamp = File('${_root.path}/$_stampPath');
      if (stamp.existsSync()) stamp.deleteSync();
      stamp.parent.createSync(recursive: true);

      final out = StringBuffer();
      final timing = WorkerTiming('format_runner');
      final inputs = <String, Uint8List>{
        for (final MapEntry(key: path, value: text) in seen.files.entries)
          path: Replay.digestOf(latin1.encode(text)),
      };
      final int code = await runFormatRequest(
        request.arguments,
        outSink: out,
        errSink: out,
        memory: memory,
        inputs: inputs,
        timing: timing,
      );
      final String line = timing.line();
      final RegExpMatch? m = RegExp(r' remembered=(\d+)').firstMatch(line);
      served = m == null ? 0 : int.parse(m[1]!);
      return (
        exitCode: code,
        log: out.toString().replaceAll(_elapsed, 'in <t> seconds'),
        outputs: {
          if (stamp.existsSync())
            _stampPath: latin1.decode(stamp.readAsBytesSync()),
        },
      );
    } finally {
      Directory.current = prev;
    }
  }

  @override
  Future<Answer> ask(Request request, {Request? seen, bool old = false}) async {
    final bool wasFull = _memory.inner.length >= _memory.maxEntries;
    final int beforeLen = _memory.inner.length;
    final Answer answer = await _run(request, seen ?? request, _memory.inner);
    if (wasFull && _memory.inner.length <= _memory.maxEntries && served == 0) {
      _memory.evicted++;
    } else if (wasFull && _memory.inner.length < beforeLen) {
      _memory.evicted++;
    }
    return answer;
  }

  @override
  Future<Answer> fresh(Request request) => _run(request, request, null);

  @override
  Future<void> idle() async {}

  @override
  Future<void> cancel(Request request, {Request? seen}) async {
    await _run(request, seen ?? request, _memory.inner);
  }

  @override
  Future<void> kill() async => _memory.reset();

  @override
  Future<void> restart() async => _memory.reset();

  @override
  Future<void> close() async {
    if (_root.existsSync()) _root.deleteSync(recursive: true);
  }
}

void main() {
  test(
    'FormatMemory evicts least-recently-used entries under sameAsFresh',
    () async {
      final String sdkVersion = Platform.version.split(' ').first;
      final memory = _CountingMemory(2);
      await sameAsFresh(
        start: () async {
          memory.reset();
          final base = Directory(
            Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
          );
          final Directory root = base.createTempSync('fmt_evict_');
          return _InProcessFormatWorker(root, memory);
        },
        edits: () => _EvictFormatEdits(
          7,
          dartPath: Platform.resolvedExecutable,
          sdkVersion: sdkVersion,
        ),
        seed: 7,
        steps: 80,
        atLeast: 1,
        cancels: true,
        dies: true,
      );
      expect(memory.evicted, greaterThan(0), reason: 'memory never evicted');
    },
  );
}
