// A dependency's summary written again between Bazel's look at it and the
// worker's read, and then back: the next answer is that of a new worker.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/file_system/file_system.dart' as fs;
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analysis_session_test_support.dart';
import 'analyzer_summary.dart';
import 'lib/worker_timing.dart';
import 'worker_test_encode.dart';

typedef _Answer = ({int code, String printed, String timing});
typedef _Request = ({List<String> args, Map<String, Uint8List> digests});

const _int = 'int answer() => 42;\n';
const _otherInt = 'int answer() => 42;\nint more() => 1;\n';
const _string = "String answer() => '';\n";

/// The digest of the file at [path], as Bazel sends it.
Uint8List _digest(String path) =>
    utf8.encode('${sha256.convert(File(path).readAsBytesSync())}');

/// A worker: what it keeps, and the summaries it reads.
final class _Worker {
  _Worker({required bool fine, required int summaryBytes})
    : cache = AnalysisCache(
        maxBytes: 256 << 20,
        sessionMinFiles: 1,
        storeMinInputs: 0,
        fineDependencies: fine,
      ),
      summaries = SummaryByteCache(maxCacheBytes: summaryBytes);

  final AnalysisCache cache;
  final SummaryByteCache summaries;

  Future<_Answer> ask(_Request request) async {
    summaries.beginRequest(request.digests, arrival: DateTime.now());
    try {
      return await _ask(request, this);
    } finally {
      summaries.endRequest();
    }
  }
}

Future<_Answer> _ask(_Request request, [_Worker? worker]) async {
  final printed = StringBuffer();
  final timing = WorkerTiming('t');
  final int code = await runCachedRequest(
    request.args,
    outSink: printed,
    errSink: printed,
    resourceProvider: worker == null
        ? PhysicalResourceProvider.INSTANCE
        : SummaryCachingResourceProvider(
            PhysicalResourceProvider.INSTANCE,
            worker.summaries,
          ),
    analysisCache: worker?.cache,
    inputDigests: request.digests,
    timing: timing,
    summaries: worker?.summaries,
  );
  return (code: code, printed: '$printed', timing: timing.line());
}

/// The lint request of a target that uses package `dep`, with a file `b.dart`
/// that holds [b].
_Request _lint(String dep, String b) {
  final RequestTarget t = target('user')
    ..files.addAll({
      'a.dart': 'int a() => 1;\n',
      'u.dart': "import 'package:dep/d.dart';\nint u = answer();\n",
      'b.dart': b,
    })
    ..summaries.add(p.join(dep, 'dep.sum'))
    ..digests.add(p.join(dep, 'dep.digest'));
  final _Request request = t.write();
  return (
    args: request.args,
    digests: {for (final path in request.digests.keys) path: _digest(path)},
  );
}

String get _out => p.join(tmp.path, 'q', 'q.sum');

/// The request that summarizes a package with a type inferred from `dep`'s.
_Request _summary(String dep, String b) {
  final String dir = p.dirname(_out);
  final String stage = p.join(dir, 'stage');
  final files = {
    'u.dart': "import 'package:dep/d.dart';\nfinal u = answer();\n",
    'b.dart': b,
  };
  for (final MapEntry(:key, :value) in files.entries) {
    File(p.join(dir, 'in', key))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(value);
  }
  final String sum = p.join(dep, 'dep.sum');
  return (
    args: [
      'summarize',
      ...['--sdk', sdkDir.path, '--sdk-summary', sdkSummary.path],
      ...['--stage-dir', stage, '--summary-root', stage, '--summary', sum],
      ...['--packages', p.join(stage, 'package_config.json')],
      ...['--out', _out, '--digest-out', p.join(dir, 'q.digest')],
      ...['--unused-inputs-out', p.join(dir, 'q.unused')],
      for (final String name in files.keys) ...[
        ...['--source', p.join(stage, 'lib', name)],
        ...['--stage-from', p.join(dir, 'in', name)],
        ...['--uri', 'package:q/$name'],
      ],
      ...['--package-record', 'q\t\t3.10', '--own-root', 'q\t$stage'],
      ...['--package-record', 'dep\t\t3.10'],
    ],
    digests: {
      for (final path in [
        sdkSummary.path,
        sum,
        for (final String name in files.keys) p.join(dir, 'in', name),
      ])
        p.normalize(path): _digest(path),
    },
  );
}

/// What a worker's answer [frame] holds.
({int code, String printed}) _response(Uint8List frame) {
  final reader = WorkerReader(frame);
  var code = 0;
  var printed = '';
  while (!reader.isDone) {
    final int tag = reader.varint();
    switch (tag >> 3) {
      case 1:
        code = reader.varint();
      case 2:
        printed = reader.string();
      default:
        reader.skip(tag & 7);
    }
  }
  return (code: code, printed: printed);
}

/// The summary that is written again during a request, and before which of the
/// reads of it that is.
typedef _Rewrite = ({String path, int turn, void Function() change});
_Rewrite? _rewrite;
int _reads = 0;

/// When a summary is written again, for a request that names it as it was.
enum _Late {
  /// Just before the worker sees the request.
  asked,

  /// Long before, as the program was held up.
  longBefore,

  /// While the worker writes the answer before, and is held up then.
  duringAnswer,
}

/// Calls [onWrite] when an answer is written, before it is.
final class _WatchedSink implements IOSink {
  _WatchedSink(StreamSink<List<int>> sink) : _sink = IOSink(sink);

  final IOSink _sink;
  void Function()? onWrite;

  @override
  void add(List<int> data) {
    onWrite?.call();
    _sink.add(data);
  }

  @override
  Future<void> flush() => _sink.flush();

  @override
  Future<void> close() => _sink.close();

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

/// Counts the reads of the file in [_rewrite].
final class _Watching extends IOOverrides {
  @override
  File createFile(String path) => switch (_rewrite) {
    final _Rewrite watched when p.equals(path, watched.path) => _WatchedFile(
      super.createFile(path),
    ),
    _ => super.createFile(path),
  };
}

final class _WatchedFile implements File {
  _WatchedFile(this._file);

  final File _file;

  @override
  String get path => _file.path;

  @override
  Uint8List readAsBytesSync() {
    if (_rewrite case final _Rewrite watched when ++_reads == watched.turn) {
      watched.change();
    }
    return _file.readAsBytesSync();
  }

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

void main() {
  IOOverrides.global = _Watching();
  setUpRequests(() => Directory.systemTemp.createTempSync('late'));

  for (final (String kind, _Request Function(String dep, String b) request) in [
    ('lint', _lint),
    ('summary', _summary),
  ]) {
    for (final fine in [false, true]) {
      for (final (String what, String seen, String late, String file) in [
        ('breaks what uses it', _int, _string, 'dep.sum'),
        ('hides an error', _string, _int, 'dep.sum'),
        if (kind == 'lint' && fine)
          ('has the digests of before', _string, _otherInt, 'dep.digest'),
      ]) {
        test('$kind${fine ? ' with fine dependencies' : ''}: a late $file '
            '$what', () async {
          final dep = Directory(p.join(tmp.path, 'dep'));
          Future<Uint8List> write(String text) async {
            await summarizeLibraries(dep, {'d.dart': text});
            return File(p.join(dep.path, file)).readAsBytesSync();
          }

          final Uint8List wrong = await write(late);
          // A worker that keeps the bytes of the summaries, and one that has
          // no room for them; for the first request, and for a later one.
          for (final int summaryBytes in [0, 16 << 20]) {
            for (final opening in [true, false]) {
              final worker = _Worker(fine: fine, summaryBytes: summaryBytes);
              if (!opening) {
                await write(_otherInt);
                await worker.ask(request(dep.path, ''));
              }
              final Uint8List right = await write(seen);
              expect(right, isNot(wrong));
              final saved = File(p.join(dep.path, file));
              final _Request asked = request(dep.path, '');
              saved.writeAsBytesSync(wrong);
              final _Answer during = await worker.ask(asked);
              expect(during.timing, contains('late=summary'));
              saved.writeAsBytesSync(right);

              for (final b in ['', 'int b = 1;\n', 'int b = 2;\n']) {
                final _Request next = request(dep.path, b);
                final _Answer kept = await worker.ask(next);
                final Uint8List? written = _written();
                final _Answer fresh = await _ask(next);
                final reason = 'opening $opening, $summaryBytes, "$b"';
                expect(kept.printed, fresh.printed, reason: reason);
                expect(kept.code, fresh.code, reason: reason);
                expect(written, _written(), reason: reason);
                expect(kept.timing, isNot(contains('late=')), reason: reason);
              }
              await worker.cache.clear();
            }
          }
        }, timeout: longTest);
      }
    }
  }

  for (final (String kind, _Request Function(String dep, String b) request) in [
    ('lint', _lint),
    ('summary', _summary),
  ]) {
    for (final (int cacheMb, _Late late) in [
      for (final cacheMb in [0, 64])
        for (final late in _Late.values) (cacheMb, late),
    ]) {
      test('$kind by the worker itself, --analysis-cache-mb=$cacheMb: a late '
          'dep.sum, ${late.name}', () async {
        final Directory before = Directory.current;
        addTearDown(() => Directory.current = before);
        Directory.current = tmp;
        // As Bazel names it.
        const named = 'bazel-out/dep';
        final dep = Directory(p.absolute(named));
        final sum = File(p.join(dep.path, 'dep.sum'));
        final input = StreamController<List<int>>();
        final output = StreamController<List<int>>();
        final sink = _WatchedSink(output.sink);
        final Future<void> done = runPersistentWorker(
          [
            '--analysis-cache-mb=$cacheMb',
            if (cacheMb > 0) ...[
              '--analysis-session-min-files=1',
              '--analysis-store-min-inputs=0',
            ],
            '--analysis-max-rss-mb=0',
          ],
          input: input.stream,
          output: sink,
          sessionTempDir: tmp.path,
          idleTrimDelay: Duration.zero,
          environment: const {},
        );
        final answers = StreamIterator<Uint8List>(WorkerFrames(output.stream));
        addTearDown(() async {
          await answers.cancel();
          await input.close();
          await output.close();
        });
        Future<({int code, String printed})> ask(_Request asked) async {
          final Uint8List sent = encodeWorkRequestForTest(
            arguments: asked.args,
            inputs: asked.digests,
          );
          input.add([...encodeVarintForTest(sent.length), ...sent]);
          expect(await answers.moveNext(), isTrue);
          return _response(answers.current);
        }

        Future<void> check(_Request asked, String reason) async {
          final ({int code, String printed}) kept = await ask(asked);
          final Uint8List? written = _written();
          final _Answer fresh = await _ask(asked);
          expect(kept.printed, fresh.printed, reason: reason);
          expect(kept.code, fresh.code, reason: reason);
          expect(written, _written(), reason: reason);
        }

        await summarizeLibraries(dep, {'d.dart': _string});
        final Uint8List wrong = sum.readAsBytesSync();
        await summarizeLibraries(dep, {'d.dart': _int});
        expect(sum.readAsBytesSync(), isNot(wrong));
        final _Request asked = request(named, '');
        const heldUp = Duration(milliseconds: 100);
        switch (late) {
          case _Late.asked:
            sum.writeAsBytesSync(wrong);
          case _Late.longBefore:
            sum.writeAsBytesSync(wrong);
            await Future<void>.delayed(heldUp);
          case _Late.duringAnswer:
            await summarizeLibraries(dep, {'d.dart': _otherInt});
            sink.onWrite = () {
              sum.writeAsBytesSync(wrong);
              sleep(heldUp);
            };
            await ask(request(named, ''));
            sink.onWrite = null;
        }
        await check(asked, 'late');
        await summarizeLibraries(dep, {'d.dart': _int});
        await check(request(named, ''), 'after');
        await input.close();
        await done;
        await answers.cancel();
        await sink.close();
      }, timeout: longTest);
    }
  }

  for (final gone in [false, true]) {
    test(
      'lint with fine dependencies: a summary ${gone ? 'removed' : 'written '
                'again'} before any read of it',
      () async {
        final dep = Directory(p.join(tmp.path, 'dep'));
        final sum = File(p.join(dep.path, 'dep.sum'));
        await summarizeLibraries(dep, {'d.dart': _string});
        final Uint8List wrong = sum.readAsBytesSync();
        await summarizeLibraries(dep, {'d.dart': _otherInt});
        final Uint8List earlier = sum.readAsBytesSync();
        await summarizeLibraries(dep, {'d.dart': _int});
        final Uint8List right = sum.readAsBytesSync();
        for (final opening in [true, false]) {
          for (var turn = 1; ; turn++) {
            final worker = _Worker(fine: true, summaryBytes: 0);
            if (!opening) {
              sum.writeAsBytesSync(earlier);
              await worker.ask(_lint(dep.path, ''));
              sum.writeAsBytesSync(right);
            }
            final _Request asked = _lint(dep.path, '');
            _reads = 0;
            _rewrite = (
              path: sum.path,
              turn: turn,
              change: () =>
                  gone ? sum.deleteSync() : sum.writeAsBytesSync(wrong),
            );
            _Answer? during;
            try {
              during = await worker.ask(asked);
            } on fs.PathNotFoundException {
              // As a new worker does, for the summary stays away.
              expect(gone, isTrue);
            }
            _rewrite = null;
            final bool turned = _reads >= turn;
            expect(during == null, gone && turned, reason: 'read $turn');
            if (turned && !gone) {
              expect(
                during?.timing,
                contains('late=summary'),
                reason: 'read $turn',
              );
            }
            sum.writeAsBytesSync(right);
            for (final b in ['', 'int b = 1;\n']) {
              final _Request next = _lint(dep.path, b);
              final _Answer kept = await worker.ask(next);
              final _Answer fresh = await _ask(next);
              expect(kept.printed, fresh.printed, reason: 'read $turn, "$b"');
              expect(kept.code, fresh.code, reason: 'read $turn, "$b"');
            }
            await worker.cache.clear();
            if (!turned) {
              expect(turn, greaterThan(2));
              break;
            }
            expect(turn, lessThan(50));
          }
        }
      },
      timeout: longTest,
    );
  }

  group('SummaryByteCache', () {
    late Directory before;
    setUp(() {
      before = Directory.current;
      Directory.current = tmp;
    });
    tearDown(() => Directory.current = before);

    /// What [cache] reads of the summary at [path] in a request that arrives
    /// [after] now and names it by the digest of [seen].
    Uint8List read(
      SummaryByteCache cache,
      String path,
      List<int> seen, {
      Duration after = Duration.zero,
    }) {
      cache.beginRequest({
        path: utf8.encode('${sha256.convert(seen)}'),
      }, arrival: DateTime.now().add(after));
      return cache.readPath(
        p.normalize(p.absolute(path)),
        File(path).readAsBytesSync,
      );
    }

    File write(String path, List<int> bytes) => File(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);

    test('takes an output written before the request without a hash', () {
      leaveWholeSecond(write('bazel-out/k8/bin/a.sum', [1]));
      final cache = SummaryByteCache();
      const later = Duration(seconds: 9);
      expect(read(cache, 'bazel-out/k8/bin/a.sum', [2], after: later), [1]);
      expect(cache.isLate, isFalse);
    });

    test('compares an output written since the request', () {
      final cache = SummaryByteCache();
      const earlier = Duration(seconds: -9);
      for (final path in ['bazel-out/k8/bin/b.sum', 'bazel-out/b.digest']) {
        write(path, [1]);
        expect(read(cache, path, [1], after: earlier), [1]);
        expect(cache.isLate, isFalse);
        write(path, [3]);
        expect(
          () => read(cache, path, [2], after: earlier),
          throwsA(isA<LateSummaryException>()),
        );
        expect(cache.isLate, isTrue);
        // Nothing more is read for that request, and nothing was kept.
        var reads = 0;
        expect(
          () => cache.readPath(p.absolute(path), () {
            reads++;
            return Uint8List(0);
          }),
          throwsA(isA<LateSummaryException>()),
        );
        expect(reads, 0);
        expect(cache.entryCount, 0);
        write(path, [2]);
        expect(read(cache, path, [2], after: earlier), [2]);
        expect(cache.isLate, isFalse);
        cache.clear();
      }
    });

    test('counts a named output that is gone as late', () {
      final cache = SummaryByteCache();
      expect(
        () => read(cache, 'bazel-out/k8/bin/gone.sum', [1]),
        throwsA(isA<LateSummaryException>()),
      );
      expect(cache.isLate, isTrue);
      cache.beginRequest({}, arrival: DateTime.now());
      expect(
        () => cache.readPath('gone.sum', File('gone.sum').readAsBytesSync),
        throwsA(isA<FileSystemException>()),
      );
      expect(cache.isLate, isFalse);
    });

    test('takes a fetched summary as it is', () {
      write('external/sdk/sdk.sum', [1]);
      expect(read(SummaryByteCache(), 'external/sdk/sdk.sum', [2]), [1]);
    });
  });
}

Uint8List? _written() =>
    File(_out).existsSync() ? File(_out).readAsBytesSync() : null;
