// A file saved between Bazel's look at it and the worker's read, and then put
// back: the next answer is that of a new worker, for lint and for summaries.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/file_system/file_system.dart' as fs;
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:path/path.dart' as p;
import 'package:rules_dart_worker/worker_protocol.dart' show blake3Of;
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analysis_session_test_support.dart';
import 'analyzer_summary.dart';
import 'lib/worker_timing.dart';

/// At which of the worker's looks at a file it is not what Bazel saw: at those
/// before one, from that one on, or at that one only.
enum _When { before, from, only }

/// Changes the file named [_name] between the worker's looks at it: [_change]
/// is told whether it is to be other than what Bazel saw.
final class _Turning {
  _Turning(this._name, this._when, this._turn, this._change) {
    if (_when == _When.before) _set(true);
  }

  final String _name;
  final _When _when;
  final int _turn;
  final void Function({required bool late}) _change;
  int _looks = 0;
  bool _late = false;

  bool get turned => _looks >= _turn;

  void _set(bool late) {
    if (late == _late) return;
    _late = late;
    _change(late: late);
  }

  void look(String path) {
    if (p.basename(path) != _name) return;
    _looks++;
    _set(switch (_when) {
      _When.before => _looks < _turn,
      _When.from => _looks >= _turn,
      _When.only => _looks == _turn,
    });
  }
}

/// What is told of each look while a file is being saved.
_Turning? _turning;

/// Watches the files that a test may save. They are watched from the start: a
/// session keeps the [File] of its first request.
final class _Watching extends IOOverrides {
  @override
  File createFile(String path) {
    final File file = super.createFile(path);
    return const {'a.dart', 'analysis_options.yaml'}.contains(p.basename(path))
        ? _Watched(file)
        : file;
  }
}

/// The parts of [File] that the worker and the tests use.
final class _Watched implements File {
  _Watched(this._file);

  final File _file;

  void _look() => _turning?.look(path);

  @override
  String get path => _file.path;

  @override
  File get absolute => _file.absolute;

  @override
  Directory get parent => _file.parent;

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _file.writeAsStringSync(contents);

  @override
  void deleteSync({bool recursive = false}) => _file.deleteSync();

  @override
  String resolveSymbolicLinksSync() => _file.resolveSymbolicLinksSync();

  @override
  Uint8List readAsBytesSync() {
    _look();
    return _file.readAsBytesSync();
  }

  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    _look();
    return _file.readAsStringSync(encoding: encoding);
  }

  @override
  bool existsSync() {
    _look();
    return _file.existsSync();
  }

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

typedef _Answer = ({int code, String printed, String timing});
typedef _Request = ({List<String> args, Map<String, Uint8List> digests});

Uint8List _digest(String path) =>
    Uint8List.fromList(sha256.convert(File(path).readAsBytesSync()).bytes);

Future<_Answer> _ask(_Request request, AnalysisCache? cache) async {
  final printed = StringBuffer();
  final timing = WorkerTiming('t');
  final int code = await runCachedRequest(
    request.args,
    outSink: printed,
    errSink: printed,
    resourceProvider: PhysicalResourceProvider.INSTANCE,
    analysisCache: cache,
    inputDigests: request.digests,
    timing: timing,
  );
  return (code: code, printed: '$printed', timing: timing.line());
}

/// How a file is not what Bazel saw: it holds another text, or it is gone.
typedef _Way = ({bool gone, _When when});

/// Asks [request] while [path] is, in [way], not what Bazel saw, with the
/// worker's [turn]th look at it as the turning point; then puts back what Bazel
/// saw. False when there were fewer looks.
Future<bool> _askWhileSaved(
  _Request request,
  AnalysisCache cache,
  String path,
  String text,
  _Way way,
  int turn,
) async {
  final String seen = File(path).readAsStringSync();
  final turning = _Turning(p.basename(path), way.when, turn, ({
    required bool late,
  }) {
    if (late && way.gone) return File(path).deleteSync();
    File(path).writeAsStringSync(late ? text : seen);
  });
  _turning = turning;
  try {
    await _ask(request, cache);
  } on Exception catch (e) {
    // A session does not expect that: the worker answers with the exception.
    expect(way.gone, isTrue);
    expect(e, anyOf(isA<FileSystemException>(), isA<fs.FileSystemException>()));
  } finally {
    _turning = null;
  }
  File(path).writeAsStringSync(seen);
  return turning.turned;
}

/// Runs [body] for each way and each turn, until a request has no further one.
Future<void> _everyTurn(
  Future<bool> Function(_Way way, int turn) body, {
  List<_When> whens = _When.values,
}) async {
  for (final gone in [false, true]) {
    for (final when in whens) {
      for (var turn = 1; ; turn++) {
        printOnFailure('gone: $gone, ${when.name} look $turn');
        if (!await body((gone: gone, when: when), turn)) break;
        expect(turn, lessThan(100));
      }
    }
  }
}

const _refused = "import '../../../../../../host.dart';\nint a() => 1;\n";
const _another = "String a() => '';\n";
const _users = "import 'a.dart';\nint u = a();\n";
const _options = 'linter:\n  rules:\n    - avoid_print\n';

/// What Bazel saw in a file, and what the file held for a while. Findings of
/// the first are missing in the second.
const Map<String, ({String file, String seen, String late})> _lintCases = {
  'a finding of its own': (
    file: 'a.dart',
    seen: "int a() {\n  print('');\n  return 1;\n}\n",
    late: 'int a() => 1;\n',
  ),
  'a finding of another file': (
    file: 'a.dart',
    seen: "String a() => '';\n",
    late: 'int a() => 1;\n',
  ),
  'an import the guard refuses': (
    file: 'a.dart',
    seen: _refused,
    late: 'int a() => 1;\n',
  ),
  'the options': (
    file: 'analysis_options.yaml',
    seen: '$_options    - prefer_single_quotes\n',
    late: _options,
  ),
};

void main() {
  IOOverrides.global = _Watching();
  setUpRequests(() => Directory.systemTemp.createTempSync('saved'));

  /// Asks for [t] with [cache] and without, and expects the same.
  Future<void> expectAsNew(RequestTarget t, AnalysisCache cache) async {
    final _Request request = t.write();
    final _Answer kept = await _ask(request, cache);
    final _Answer fresh = await _ask(request, null);
    expect(kept.printed, fresh.printed, reason: kept.timing);
    expect(kept.code, fresh.code);
  }

  /// Runs [prepare]'s target, then [change]d while its file [saved] is not what
  /// Bazel saw, and expects the answers after to be those of a new worker.
  Future<void> lint(
    Future<RequestTarget> Function() prepare,
    Future<void> Function(RequestTarget t) change, {
    required String saved,
    required String late,
    required bool opening,
    List<_When> whens = _When.values,
  }) => _everyTurn((way, turn) async {
    final AnalysisCache cache = newCache();
    try {
      final RequestTarget t = await prepare();
      if (!opening) {
        expect((await _ask(t.write(), cache)).timing, contains('session=new'));
      }
      await change(t);
      final _Request request = t.write();
      final String path = request.digests.keys.singleWhere(
        (path) => p.basename(path) == saved,
      );
      final bool turned = await _askWhileSaved(
        request,
        cache,
        path,
        late,
        way,
        turn,
      );
      for (final text in ['String b = "", c = "";\n', 'String b = "";\n']) {
        t.files['b.dart'] = text;
        await expectAsNew(t, cache);
      }
      return turned;
    } finally {
      await cache.clear();
    }
  }, whens: whens);

  for (final opening in [true, false]) {
    final where = opening ? 'opening a session' : 'in a session';
    // In parts, and those of one case apart, as a shard gets neighbours: the
    // worker looks at the options ten times as often as at a source, and all
    // those turns together take minutes on Windows.
    for (final _When when in _When.values) {
      for (final MapEntry(key: String what, value: c) in _lintCases.entries) {
        test('lint, $where: $what, late ${when.name} a look', () async {
          await lint(
            () async => target('saved')
              ..options = _options
              ..files.addAll({
                'a.dart': 'int a() => 1;\n',
                'u.dart': _users,
                'b.dart': 'int b = 1;\n',
              }),
            (t) async => c.file.endsWith('.yaml')
                ? t.options = c.seen
                : t.files[c.file] = c.seen,
            saved: c.file,
            late: c.late,
            opening: opening,
            whens: [when],
          );
        }, timeout: longTest);
      }
    }

    test('lint, $where: a file that names a package its pubspec did '
        'not', () async {
      final dep = Directory(p.join(tmp.path, 'named'))
        ..createSync(recursive: true);
      await summarizeDep(dep, 'int answer() => 42;\n');
      await lint(
        () async => target('names')
          ..named = true
          ..extraPackages.add('pkg\tdep\t../dep\t3.0\t')
          ..summaries.add(p.join(dep.path, 'dep.sum'))
          ..options =
              'linter:\n  rules:\n    depend_on_referenced_packages: true\n'
          ..files.addAll({'a.dart': 'int a() => 1;\n', 'b.dart': ''}),
        (t) async => t.files['a.dart'] =
            "import 'package:dep/d.dart';\nint a() => answer();\n",
        saved: 'a.dart',
        late: 'int a() => 1;\n',
        opening: opening,
      );
    }, timeout: longTest);
  }

  for (final (String how, String summary) in [
    ('swapped in', 'int answer() => 43;\n'),
    ('with another library', 'int answer() => 43;\nint more() => 1;\n'),
  ]) {
    test('lint: a file saved with a dependency summary $how', () async {
      final dep = Directory(p.join(tmp.path, 'dep'))
        ..createSync(recursive: true);
      await lint(
        () async {
          await summarizeDep(dep, 'int answer() => 42;\n');
          return target('with_dep')
            ..files.addAll({
              'a.dart': 'int a() => 1;\n',
              'u.dart': "import 'package:dep/d.dart';\nint u = answer();\n",
              'b.dart': '',
            })
            ..summaries.add(p.join(dep.path, 'dep.sum'));
        },
        (t) async {
          await summarizeDep(dep, summary);
          t.files['a.dart'] = 'String a() => 1;\n';
        },
        saved: 'a.dart',
        late: 'int a() => 1;\n',
        opening: false,
      );
    }, timeout: longTest);
  }

  test('with digests that are not the SHA-256 of a file, lint keeps no session '
      'and answers as a new worker', () async {
    for (final Uint8List Function(String path) digest in [
      // As long as one of BLAKE3, and as one of SHA-1.
      (path) => Uint8List.fromList(sha256.convert([1, ..._digest(path)]).bytes),
      (path) => Uint8List.sublistView(_digest(path), 12),
    ]) {
      final AnalysisCache cache = newCache();
      final RequestTarget t = target('other')..files['u.dart'] = _users;
      for (final text in ['int a() => 1;\n', "String a() => '';\n"]) {
        t.files['a.dart'] = text;
        final _Request request = t.write();
        final _Answer kept = await _ask((
          args: request.args,
          digests: {
            for (final String path in request.digests.keys) path: digest(path),
          },
        ), cache);
        expect(kept.timing, isNot(contains('session=')));
        expect(kept.printed, (await _ask(request, null)).printed);
      }
      await cache.clear();
    }
  });

  test('with the BLAKE3 digests that Bazel sends, lint keeps its session, '
      'but nothing of a file that was saved', () async {
    final AnalysisCache cache = newCache();
    final RequestTarget t = target('blake3')..files['u.dart'] = _users;
    _Request blake3(_Request request) => (
      args: request.args,
      digests: {
        for (final String path in request.digests.keys)
          path: utf8.encode(
            '${Digest(blake3Of(File(path).readAsBytesSync()))}',
          ),
      },
    );
    Future<void> asFresh(String text, String state) async {
      t.files['a.dart'] = text;
      final _Request request = blake3(t.write());
      final _Answer kept = await _ask(request, cache);
      final _Answer fresh = await _ask(request, null);
      expect(kept.code, fresh.code, reason: kept.printed);
      expect(kept.printed, fresh.printed);
      expect(kept.timing, contains(state));
    }

    await asFresh('int a() => 1;\n', 'session=new');
    await asFresh('int a() => 2;\n', 'session=hit');
    t.files['a.dart'] = "String a() => '';\n";
    final _Request request = blake3(t.write());
    final a = File(
      request.digests.keys.singleWhere((path) => p.basename(path) == 'a.dart'),
    )..writeAsStringSync('int a() => 3;\n');
    await _ask(request, cache);
    a.writeAsStringSync("String a() => '';\n");
    await asFresh("String a() => '';\n", 'session=new');
    await cache.clear();
  });

  // On Windows a summary keeps no session, but its record: the edit that changes
  // no API is answered from it.
  final hit = Platform.isWindows ? 'replay=miss' : 'session=hit';
  for (final (String kind, int sessions) in [
    ('session', defaultAnalysisSessionFiles),
    ('record', 0),
  ]) {
    for (final opening in [true, false]) {
      for (final (String what, String seen, String late) in [
        ('another API', _another, 'num a() => 1;\n'),
        ('the API of before', _another, 'int a() => 2;\n'),
        ('nothing the guard refuses', _refused, 'int a() => 1;\n'),
      ]) {
        test('summary, ${opening ? 'first' : 'later'} request, $kind: a file '
            'saved with $what', () async {
          await _everyTurn((way, turn) async {
            final cache = AnalysisCache(
              maxBytes: 256 << 20,
              sessionFiles: sessions,
              sessionMinFiles: 1,
              storeMinInputs: 0,
            );
            try {
              final String dir = p.join(tmp.path, 'summary');
              final files = {
                'a.dart': 'int a() => 1;\n',
                'u.dart': "import 'a.dart';\nfinal u = a();\n",
                'b.dart': 'int b() => 1;\n',
              };
              if (!opening) await _ask(_summary(dir, files), cache);
              files['a.dart'] = seen;
              final bool turned = await _askWhileSaved(
                _summary(dir, files),
                cache,
                p.join(dir, 'in', 'a.dart'),
                late,
                way,
                turn,
              );
              for (final (text, state) in [
                ('int b() => 2;\n', ''),
                ('int c() => 2;\n', kind == 'session' ? hit : 'replay=miss'),
                ('int c() => 3;\n', 'replay=hit'),
              ]) {
                files['b.dart'] = text;
                final _Request request = _summary(dir, files);
                final _Answer kept = await _ask(request, cache);
                final List<Uint8List> written = _written(dir);
                final _Answer fresh = await _ask(request, null);
                expect(kept.code, fresh.code, reason: kept.printed);
                expect(kept.printed, fresh.printed);
                if (seen == _refused) {
                  expect(fresh.printed, contains('host.dart'));
                  continue;
                }
                expect(kept.code, 0, reason: kept.printed);
                expect(kept.timing, contains(state));
                if (Platform.isWindows) {
                  expect(kept.timing, isNot(contains('session=')));
                }
                expect(written, _written(dir), reason: kept.timing);
              }
              return turned;
            } finally {
              await cache.clear();
            }
          });
        }, timeout: longTest);
      }
    }
  }
}

/// The summary and the digest file that a request of [_summary] wrote, if any.
List<Uint8List> _written(String dir) => [
  for (final name in ['q.sum', 'q.digest'])
    if (File(p.join(dir, name)) case final File file when file.existsSync())
      file.readAsBytesSync(),
];

/// Writes package `q` of [files], by name, to [dir], and returns the request
/// that summarizes it.
_Request _summary(String dir, Map<String, String> files) {
  final String stage = p.join(dir, 'stage');
  final inputs = <String>[sdkSummary.path];
  for (final MapEntry(:key, :value) in files.entries) {
    final String path = p.join(dir, 'in', key);
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(value);
    inputs.add(path);
  }
  return (
    args: [
      'summarize',
      ...['--sdk', sdkDir.path, '--sdk-summary', sdkSummary.path],
      ...['--stage-dir', stage, '--summary-root', stage],
      ...['--packages', p.join(stage, 'package_config.json')],
      ...['--out', p.join(dir, 'q.sum')],
      ...['--digest-out', p.join(dir, 'q.digest')],
      ...['--unused-inputs-out', p.join(dir, 'q.unused')],
      for (final String name in files.keys) ...[
        ...['--source', p.join(stage, 'lib', name)],
        ...['--stage-from', p.join(dir, 'in', name)],
        ...['--uri', 'package:q/$name'],
      ],
      ...['--package-record', 'q\t\t3.10', '--own-root', 'q\t$stage'],
    ],
    digests: {
      for (final String path in inputs) p.normalize(path): _digest(path),
    },
  );
}
