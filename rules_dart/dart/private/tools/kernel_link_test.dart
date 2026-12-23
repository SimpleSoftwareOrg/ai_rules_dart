// Tests the `kernel_link` persistent worker's top-level error handler: a
// request that fails before linking still gets an answered response, and the
// error is also written to stderr (Bazel keeps worker stderr in the worker
// log). And its timing line (`--worker-timing`): one per request, naming what
// the caches served and why they dropped what they kept, and none when off.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'kernel_link.dart' show KernelLinkCache;
import 'lib/worker_protocol.dart' show WorkerFrames, WorkerReader;

late String _toolDillPath;
late String _dartBin;
late Directory _tmp;

void main(List<String> args) {
  final r = Runfiles.create();
  if (args.length >= 2) {
    _toolDillPath = r.rlocation(args[0]);
    // `kernel_link` is an AOT snapshot: `dartaotruntime`, next to `dart`, runs it.
    final String dart = r.rlocation(args[1]);
    _dartBin =
        '${File(dart).parent.path}/dartaotruntime'
        '${Platform.isWindows ? '.exe' : ''}';
  } else {
    _toolDillPath = '';
    _dartBin = '';
  }

  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('kernel_link_test.');
  });

  tearDown(() {
    _tmp.deleteSync(recursive: true);
  });

  test('default cache cap is 512 MB for one shared multiplex worker', () {
    expect(KernelLinkCache().maxCacheBytes, 512 * 1024 * 1024);
  });

  test(
    'persistent worker answers a failing request and logs to stderr',
    skip: _toolDillPath.isEmpty ? 'kernel_link worker not in runfiles' : null,
    () async {
      final Process proc = await Process.start(_dartBin, [
        _toolDillPath,
        '--persistent_worker',
      ]);
      final Future<String> stderrFuture = proc.stderr
          .transform(utf8.decoder)
          .join();
      // A `@`-file that does not exist: param expansion throws before any
      // linking runs, exercising the worker's top-level handler.
      proc.stdin.add(
        _requestFrameForTest(['@${_tmp.path}/no-such-param-file.txt'], 5),
      );
      await proc.stdin.flush();
      final (
        int code,
        String output,
        int requestId,
      ) = await _readResponseForTest(StreamIterator(proc.stdout))
          .timeout(const Duration(minutes: 2));
      expect(requestId, 5);
      expect(code, 1);
      expect(output, contains('unhandled exception'));
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      expect(await stderrFuture, contains('unhandled exception'));
    },
  );

  group('a module whose kernels are bundled', () {
    final String? skip = _toolDillPath.isEmpty
        ? 'kernel_link worker not in runfiles'
        : null;

    /// A module `dep` of three kernels, `a` (imports `b`), `b` and `c`, and an
    /// entry that imports `a`: one file per kernel when [bundled] is false,
    /// else `a` and `b` in one bundle and `c` in another.
    List<String> write({
      required bool bundled,
      int offsetOfB = 3,
      bool dropOffsetOfB = false,
    }) {
      final name = bundled ? 'bundled' : 'plain';
      File('${_tmp.path}/$name/entry/index.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": ["dep/lib/a.dart"]}]}',
        );
      File('${_tmp.path}/$name/entry/entry.dill').writeAsStringSync('E');
      const kernels = [
        ('0.dill', 'dep/lib/a.dart', ['dep/lib/b.dart'], 'AAA'),
        ('1.dill', 'dep/lib/b.dart', <String>[], 'BB'),
        ('2.dill', 'dep/lib/c.dart', <String>[], 'C'),
      ];
      final entries = <Map<String, Object>>[];
      for (final (
            int i,
            (String dill, String key, List<String> imports, String bytes),
          )
          in kernels.indexed) {
        entries.add({
          'dill': dill,
          'defines': [key],
          'imports': imports,
          if (bundled) ...{
            'bundle': i < 2 ? 'k0.bin' : 'k1.bin',
            if (!(dropOffsetOfB && i == 1)) 'offset': i == 1 ? offsetOfB : 0,
            'length': bytes.length,
          },
        });
        if (!bundled) {
          File('${_tmp.path}/$name/dep/$dill')
            ..createSync(recursive: true)
            ..writeAsStringSync(bytes);
        }
      }
      if (bundled) {
        File('${_tmp.path}/$name/dep/k0.bin')
          ..createSync(recursive: true)
          ..writeAsStringSync('AAABB');
        File('${_tmp.path}/$name/dep/k1.bin').writeAsStringSync('C');
      }
      File('${_tmp.path}/$name/dep/index.json').writeAsStringSync(
        jsonEncode({'version': bundled ? 2 : 1, 'sccs': entries}),
      );
      return [
        '${_tmp.path}/$name/out.dill',
        '${_tmp.path}/$name/entry',
        '${_tmp.path}/$name/dep',
      ];
    }

    test(
      'links the same bytes as a module of one file per kernel',
      skip: skip,
      () async {
        for (final bundled in [false, true]) {
          final List<String> args = write(bundled: bundled);
          final ProcessResult result = await Process.run(_dartBin, [
            _toolDillPath,
            ...args,
          ]);
          expect(result.exitCode, 0, reason: '${result.stderr}');
        }
        final List<int> plain = File('${_tmp.path}/plain/out.dill')
            .readAsBytesSync();
        final List<int> bundled = File('${_tmp.path}/bundled/out.dill')
            .readAsBytesSync();
        // The entry and the two kernels it reaches; `c` is not reached.
        expect(
          utf8.decode(plain),
          allOf(
            startsWith('E'),
            contains('AAA'),
            contains('BB'),
            isNot(contains('C')),
          ),
        );
        expect(bundled, plain);
      },
    );

    test('writes the base after the delta when asked to', skip: skip, () async {
      final keys = File('${_tmp.path}/base.keys')
        ..writeAsStringSync('dep/lib/b.dart\n');
      final base = File('${_tmp.path}/base.dill')..writeAsStringSync('BASE');
      final List<String> args = write(bundled: false);
      final ProcessResult result = await Process.run(_dartBin, [
        _toolDillPath,
        '--base-keys',
        keys.path,
        '--append-base',
        base.path,
        ...args,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(File(args.first).readAsStringSync(), 'EAAABASE');
    });

    test(
      'names the kernel an index puts outside its bundle',
      skip: skip,
      () async {
        final List<String> args = write(bundled: true, offsetOfB: 9);
        final ProcessResult result = await Process.run(_dartBin, [
          _toolDillPath,
          ...args,
        ]);
        expect(result.exitCode, isNot(0));
        expect('${result.stderr}', contains('the index lists'));
        expect('${result.stderr}', contains('dep:1.dill'));
      },
    );

    test(
      'a missing offset fails naming the kernel and its bundle',
      skip: skip,
      () async {
        final List<String> args = write(bundled: true, dropOffsetOfB: true);
        final ProcessResult result = await Process.run(_dartBin, [
          _toolDillPath,
          ...args,
        ]);
        expect(result.exitCode, isNot(0));
        expect('${result.stderr}', contains('dep:1.dill'));
        expect('${result.stderr}', contains('dep/k0.bin'));
        expect('${result.stderr}', isNot(contains("type 'Null'")));
      },
    );

    test(
      'writes and skips --base-keys identically for bundled and plain modules',
      skip: skip,
      () async {
        for (final bundled in [false, true]) {
          final name = bundled ? 'bundled' : 'plain';
          final List<String> args = write(bundled: bundled);
          final baseKeys = '${_tmp.path}/$name/base.keys';
          final ProcessResult seed = await Process.run(_dartBin, [
            _toolDillPath,
            '--seed-module',
            '${_tmp.path}/$name/dep',
            '--write-keys',
            baseKeys,
            '${_tmp.path}/$name/base.dill',
          ]);
          expect(seed.exitCode, 0, reason: '${seed.stderr}');
          final ProcessResult delta = await Process.run(_dartBin, [
            _toolDillPath,
            '--base-keys',
            baseKeys,
            '${_tmp.path}/$name/delta.dill',
            ...args.skip(1),
          ]);
          expect(delta.exitCode, 0, reason: '${delta.stderr}');
        }
        expect(
          File('${_tmp.path}/bundled/base.dill').readAsBytesSync(),
          File('${_tmp.path}/plain/base.dill').readAsBytesSync(),
        );
        expect(
          File('${_tmp.path}/bundled/delta.dill').readAsBytesSync(),
          File('${_tmp.path}/plain/delta.dill').readAsBytesSync(),
        );
      },
    );
  });

  group('gather buffer across kernel sizes and worker requests', () {
    final String? skip = _toolDillPath.isEmpty
        ? 'kernel_link worker not in runfiles'
        : null;

    Uint8List filled(int length, int seed) => Uint8List.fromList([
      for (var i = 0; i < length; i++) (seed + i) & 0xff,
    ]);

    test(
      'preserves exact bytes across boundary, empty, and oversized kernels',
      skip: skip,
      () async {
        const int bufferBytes = 1 << 18;
        final Uint8List platformBytes = filled(33, 1);
        final Uint8List entryBytes = filled(50, 17);
        // Dependency order is reversed relative to import chain: entry -> d0 ->
        // ... -> d6, so `_emitLinked` emits d6 .. d0 after entry.
        final payloads = <Uint8List>[
          filled(25, 99), // trailing small kernel flushed on close
          filled(300 * 1024, 71), // oversized (> 256 KB) direct write
          filled(17, 55), // small kernel flushed before oversized kernel
          filled(bufferBytes, 43), // exact buffer size (256 KB)
          Uint8List(0), // empty kernel at full buffer boundary
          filled(bufferBytes - 100, 31), // fills buffer to exact capacity
          filled(50, 23), // initial small dep kernel (50 + 50 entry = 100)
        ];
        final dir = Directory('${_tmp.path}/gather')..createSync();
        File('${dir.path}/platform.dill').writeAsBytesSync(platformBytes);

        final entryDir = Directory('${dir.path}/entry')..createSync();
        File('${entryDir.path}/entry.dill').writeAsBytesSync(entryBytes);
        File('${entryDir.path}/index.json').writeAsStringSync(
          jsonEncode({
            'version': 1,
            'sccs': [
              {
                'dill': 'entry.dill',
                'defines': <String>[],
                'imports': ['dep/lib/k0.dart'],
              },
            ],
          }),
        );

        final depDir = Directory('${dir.path}/dep')..createSync();
        final sccs = <Map<String, Object>>[];
        for (var i = 0; i < payloads.length; i++) {
          final dill = '$i.dill';
          File('${depDir.path}/$dill').writeAsBytesSync(payloads[i]);
          sccs.add({
            'dill': dill,
            'defines': ['dep/lib/k$i.dart'],
            'imports': i + 1 < payloads.length
                ? ['dep/lib/k${i + 1}.dart']
                : <String>[],
          });
        }
        File('${depDir.path}/index.json')
            .writeAsStringSync(jsonEncode({'version': 1, 'sccs': sccs}));

        final outPath = '${dir.path}/out.dill';
        final ProcessResult result = await Process.run(_dartBin, [
          _toolDillPath,
          '--platform',
          '${dir.path}/platform.dill',
          outPath,
          entryDir.path,
          depDir.path,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');

        final expected = BytesBuilder(copy: false)
          ..add(platformBytes)
          ..add(entryBytes);
        payloads.reversed.forEach(expected.add);
        expect(File(outPath).readAsBytesSync(), expected.toBytes());
      },
    );

    test(
      'reuses gather buffer across worker requests including emit failures',
      skip: skip,
      () async {
        final dir = Directory('${_tmp.path}/worker_gather')..createSync();
        // Request 1: large entry + dep kernel to populate the buffer with 0xAA.
        final r1Entry = Directory('${dir.path}/r1_entry')..createSync();
        final r1Bytes = Uint8List(200 * 1024)..fillRange(0, 200 * 1024, 0xAA);
        File('${r1Entry.path}/entry.dill').writeAsBytesSync(r1Bytes);
        File('${r1Entry.path}/index.json').writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": []}]}',
        );

        // Request 2: valid entry buffered in `_gathered`, followed by a bundled
        // dep whose out-of-range offset throws inside `_emitLinked`.
        final r2Entry = Directory('${dir.path}/r2_entry')..createSync();
        final r2EntryBytes = Uint8List(32)..fillRange(0, 32, 0xCC);
        File('${r2Entry.path}/entry.dill').writeAsBytesSync(r2EntryBytes);
        File('${r2Entry.path}/index.json').writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": ["dep/lib/bad.dart"]}]}',
        );
        final r2Dep = Directory('${dir.path}/r2_dep')..createSync();
        File('${r2Dep.path}/bundle.bin').writeAsBytesSync(Uint8List(4));
        File('${r2Dep.path}/index.json').writeAsStringSync(
          '{"version": 2, "sccs": [{"dill": "bad.dill", '
          '"defines": ["dep/lib/bad.dart"], "imports": [], '
          '"bundle": "bundle.bin", "offset": 99, "length": 4}]}',
        );

        // Request 3: small entry kernel with 0x55 bytes; must not see 0xAA/0xCC.
        final r3Entry = Directory('${dir.path}/r3_entry')..createSync();
        final r3Bytes = Uint8List(19)..fillRange(0, 19, 0x55);
        File('${r3Entry.path}/entry.dill').writeAsBytesSync(r3Bytes);
        File('${r3Entry.path}/index.json').writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": []}]}',
        );

        final out1 = '${dir.path}/out1.dill';
        final out2 = '${dir.path}/out2.dill';
        final out3 = '${dir.path}/out3.dill';
        final Process proc = await Process.start(_dartBin, [
          _toolDillPath,
          '--persistent_worker',
        ]);
        final StreamIterator<List<int>> it = StreamIterator(proc.stdout);
        for (final (id, args) in [
          (1, [out1, r1Entry.path]),
          (2, [out2, r2Entry.path, r2Dep.path]),
          (3, [out3, r3Entry.path]),
        ]) {
          proc.stdin.add(_requestFrameForTest(args, id));
          await proc.stdin.flush();
          final (
            int code,
            String output,
            int gotId,
          ) = await _readResponseForTest(it)
              .timeout(const Duration(minutes: 2));
          expect(gotId, id);
          if (id == 2) {
            expect(code, isNot(0));
            expect(output, contains('the index lists'));
          } else {
            expect(code, 0, reason: output);
          }
        }
        await proc.stdin.close();
        expect(await proc.exitCode, 0);
        expect(File(out1).readAsBytesSync(), r1Bytes);
        expect(File(out3).readAsBytesSync(), r3Bytes);
      },
    );
  });

  group('with --worker-timing', () {
    final String? skip = _toolDillPath.isEmpty
        ? 'kernel_link worker not in runfiles'
        : null;

    /// Writes an entry module that imports the one library of a dependency
    /// module, and returns the link's arguments.
    List<String> writeModules() {
      File('${_tmp.path}/entry/index.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": ["dep/lib/a.dart"]}]}',
        );
      File('${_tmp.path}/entry/entry.dill').writeAsStringSync('entry');
      File('${_tmp.path}/dep/index.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "0.dill", '
          '"defines": ["dep/lib/a.dart"], "imports": []}]}',
        );
      File('${_tmp.path}/dep/0.dill').writeAsStringSync('dep');
      return [
        '${_tmp.path}/out.dill',
        '${_tmp.path}/entry',
        '${_tmp.path}/dep',
      ];
    }

    /// Each input's digest, as Bazel sends it: [dep] for the dependency's
    /// kernel.
    Map<String, Uint8List> digests(int dep) => {
      for (final (String path, int digest) in [
        ('entry/index.json', 1),
        ('entry/entry.dill', 2),
        ('dep/index.json', 3),
        ('dep/0.dill', dep),
      ])
        '${_tmp.path}/$path': Uint8List.fromList([digest]),
    };

    test(
      'writes one line per request: the phases, what the caches did, and '
      'why they dropped what they kept',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        final Process proc = await Process.start(_dartBin, [
          _toolDillPath,
          '--persistent_worker',
          '--worker-timing',
        ]);
        final Future<String> stderrFuture = proc.stderr
            .transform(utf8.decoder)
            .join();
        final responses = StreamIterator<List<int>>(proc.stdout);
        for (final (int id, int dep) in [(1, 4), (2, 4), (3, 5)]) {
          proc.stdin.add(_requestFrameForTest(args, id, inputs: digests(dep)));
          await proc.stdin.flush();
          final (
            int code,
            String output,
            int requestId,
          ) = await _readResponseForTest(responses)
              .timeout(const Duration(minutes: 2));
          expect((code, output, requestId), (0, '', id));
        }
        await proc.stdin.close();
        expect(await proc.exitCode, 0);
        expect(File('${_tmp.path}/out.dill').readAsStringSync(), 'entrydep');
        final List<String> lines = const LineSplitter().convert(
          await stderrFuture,
        );
        final phases =
            'kernel_link: timing ${RegExp.escape(args.first)} '
            r'total=\d+ms index=\d+ms walk=\d+ms read=\d+ms write=\d+ms '
            'kernels=2';
        expect(lines, [
          matches(
            RegExp(
              '^$phases hits=0 reads=4 stale=0 evicted=0 uncacheable=0 '
              'cache=0MB exit=0 '
              r'reason=cold-start: the first request of this worker$',
            ),
          ),
          matches(
            RegExp(
              '^$phases hits=4 reads=0 stale=0 evicted=0 uncacheable=0 '
              r'cache=0MB exit=0$',
            ),
          ),
          matches(
            RegExp(
              '^$phases hits=3 reads=1 stale=1 evicted=0 uncacheable=0 '
              'cache=0MB exit=0 '
              r'reason=changed: 1 cached inputs had new contents$',
            ),
          ),
        ]);
      },
    );

    /// Links [args] [times] times in one worker started with [flags], each
    /// request with the digests [digests] gives for [dep], and returns the
    /// worker's timing lines.
    Future<List<String>> linkInWorker(
      List<String> args, {
      List<String> flags = const [],
      int times = 2,
      int dep = 4,
    }) async {
      final Process proc = await Process.start(_dartBin, [
        _toolDillPath,
        '--persistent_worker',
        '--worker-timing',
        ...flags,
      ]);
      final Future<String> stderrFuture = proc.stderr
          .transform(utf8.decoder)
          .join();
      final responses = StreamIterator<List<int>>(proc.stdout);
      for (var id = 1; id <= times; id++) {
        proc.stdin.add(_requestFrameForTest(args, id, inputs: digests(dep)));
        await proc.stdin.flush();
        final (
          int code,
          String output,
          int requestId,
        ) = await _readResponseForTest(responses)
            .timeout(const Duration(minutes: 2));
        expect((code, output, requestId), (0, '', id));
      }
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      return const LineSplitter().convert(await stderrFuture);
    }

    test(
      'keeps a kernel of an app-sized link, which a 128 MB budget did not',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        // A kernel over the old 16 MB single-kernel limit (a sixteenth of the
        // old 128 MB budget would not hold the kernels of a 60k-file app).
        final big = Uint8List(20 << 20);
        File('${_tmp.path}/dep/0.dill').writeAsBytesSync(big);
        final List<String> lines = await linkInWorker(args);
        expect(lines, [
          matches(RegExp(' hits=0 reads=4 stale=0 evicted=0 uncacheable=0 ')),
          matches(RegExp(' hits=4 reads=0 stale=0 evicted=0 uncacheable=0 ')),
        ]);
        expect(
          File('${_tmp.path}/out.dill').lengthSync(),
          'entry'.length + big.length,
        );
      },
    );

    test(
      'keeps no more than --max-cache-mb, the last one given',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        File('${_tmp.path}/dep/0.dill').writeAsBytesSync(Uint8List(2 << 20));
        final List<String> lines = await linkInWorker(
          args,
          flags: ['--max-cache-mb=64', '--max-cache-mb=1'],
        );
        expect(lines, [
          matches(RegExp(' hits=0 reads=4 stale=0 evicted=0 uncacheable=1 ')),
          matches(
            RegExp(
              ' hits=3 reads=1 stale=0 evicted=0 uncacheable=1 .* '
              r'reason=uncacheable: 1 inputs over the size limits$',
            ),
          ),
        ]);
        final List<String> none = await linkInWorker(
          args,
          flags: ['--max-cache-mb=0'],
        );
        expect(none.last, matches(RegExp(' hits=0 reads=4 .* uncacheable=4 ')));
        expect(
          File('${_tmp.path}/out.dill').lengthSync(),
          'entry'.length + (2 << 20),
        );
      },
    );

    test('writes nothing when it is off', skip: skip, () async {
      final List<String> args = writeModules();
      final Process proc = await Process.start(_dartBin, [
        _toolDillPath,
        '--persistent_worker',
      ]);
      final Future<String> stderrFuture = proc.stderr
          .transform(utf8.decoder)
          .join();
      proc.stdin.add(_requestFrameForTest(args, 1, inputs: digests(4)));
      await proc.stdin.flush();
      final (int code, _, _) = await _readResponseForTest(
        StreamIterator<List<int>>(proc.stdout),
      ).timeout(const Duration(minutes: 2));
      expect(code, 0);
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      expect(await stderrFuture, isEmpty);
    });

    test(
      'is on by itself with $_timingEnv=1, and off without it',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        final ProcessResult on = await Process.run(
          _dartBin,
          [_toolDillPath, ...args],
          environment: {_timingEnv: '1'},
        );
        expect(on.exitCode, 0, reason: '${on.stderr}');
        expect(
          on.stderr,
          matches(
            RegExp(
              r'^kernel_link: timing \S+ total=\d+ms .* exit=0 '
              r'reason=cold-start: the first request of this worker\n$',
            ),
          ),
        );
        final ProcessResult off = await Process.run(
          _dartBin,
          [_toolDillPath, ...args],
          environment: {_timingEnv: ''},
        );
        expect(off.exitCode, 0, reason: '${off.stderr}');
        expect(off.stderr, isEmpty);
      },
    );

    test(
      'multiplex worker serves concurrent requests sharing cache',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        final out1 = '${_tmp.path}/out1.dill';
        final out2 = '${_tmp.path}/out2.dill';
        final Process proc = await Process.start(_dartBin, [
          _toolDillPath,
          '--persistent_worker',
          '--worker-timing',
        ]);
        final Future<String> stderrFuture = proc.stderr
            .transform(utf8.decoder)
            .join();
        // Send two concurrent requests back-to-back without awaiting the first.
        proc.stdin.add(
          _requestFrameForTest([out1, ...args.skip(1)], 10, inputs: digests(4)),
        );
        proc.stdin.add(
          _requestFrameForTest([out2, ...args.skip(1)], 11, inputs: digests(4)),
        );
        await proc.stdin.flush();
        await proc.stdin.close();
        final List<Uint8List> frames = await WorkerFrames(proc.stdout)
            .toList()
            .timeout(const Duration(minutes: 2));
        expect(await proc.exitCode, 0);
        final got = <(int, String, int)>[];
        for (final frame in frames) {
          final reader = WorkerReader(frame);
          var code = 0;
          var output = '';
          var requestId = 0;
          while (!reader.isDone) {
            final int tag = reader.varint();
            switch (tag >> 3) {
              case 1:
                code = reader.varint();
              case 2:
                output = utf8.decode(reader.bytes());
              case 3:
                requestId = reader.varint();
              default:
                reader.skip(tag & 7);
            }
          }
          got.add((code, output, requestId));
        }
        expect(got, [(0, '', 10), (0, '', 11)]);
        expect(File(out1).readAsStringSync(), 'entrydep');
        expect(File(out2).readAsStringSync(), 'entrydep');
        final List<String> lines = const LineSplitter().convert(
          await stderrFuture,
        );
        expect(lines, [
          matches(RegExp(' hits=0 reads=4 ')),
          matches(RegExp(' hits=4 reads=0 ')),
        ]);
      },
    );
  });
}

const _timingEnv = 'RULES_DART_WORKER_TIMING';

void _writeVarintForTest(BytesBuilder out, int value) {
  var rest = value;
  while (rest >= 0x80) {
    out.addByte((rest & 0x7f) | 0x80);
    rest >>= 7;
  }
  out.addByte(rest);
}

/// One framed `WorkRequest` carrying [arguments] and the digest of each of
/// [inputs] as request [requestId].
Uint8List _requestFrameForTest(
  List<String> arguments,
  int requestId, {
  Map<String, Uint8List> inputs = const {},
}) {
  final message = BytesBuilder();
  for (final argument in arguments) {
    message.addByte(0x0a);
    final Uint8List bytes = utf8.encode(argument);
    _writeVarintForTest(message, bytes.length);
    message.add(bytes);
  }
  for (final MapEntry<String, Uint8List> input in inputs.entries) {
    final entry = BytesBuilder()..addByte(0x0a);
    final Uint8List path = utf8.encode(input.key);
    _writeVarintForTest(entry, path.length);
    entry
      ..add(path)
      ..addByte(0x12);
    _writeVarintForTest(entry, input.value.length);
    entry.add(input.value);
    final Uint8List bytes = entry.toBytes();
    message.addByte(0x12);
    _writeVarintForTest(message, bytes.length);
    message.add(bytes);
  }
  message.addByte(0x18);
  _writeVarintForTest(message, requestId);
  final frame = BytesBuilder();
  final Uint8List payload = message.toBytes();
  _writeVarintForTest(frame, payload.length);
  frame.add(payload);
  return frame.toBytes();
}

/// Reads one framed `WorkResponse` from [it] as (exit code, output, request
/// id). Bytes after the response are dropped, so [it] serves one worker that
/// answers one request at a time.
Future<(int, String, int)> _readResponseForTest(
  StreamIterator<List<int>> it,
) async {
  final buf = <int>[];
  var pos = 0;
  Future<int> byte() async {
    while (pos >= buf.length) {
      if (!await it.moveNext()) {
        throw StateError('worker stdout ended mid-response');
      }
      buf.addAll(it.current);
    }
    return buf[pos++];
  }

  Future<int> varint() async {
    var result = 0;
    var shift = 0;
    while (true) {
      final int b = await byte();
      result |= (b & 0x7f) << shift;
      if (b < 0x80) return result;
      shift += 7;
    }
  }

  Future<Uint8List> bytes(int n) async {
    final out = <int>[];
    while (out.length < n) {
      out.add(await byte());
    }
    return Uint8List.fromList(out);
  }

  final Uint8List payload = await bytes(await varint());
  var exitCode = 0;
  var output = '';
  var requestId = 0;
  var p = 0;
  int v() {
    var r = 0;
    var s = 0;
    while (true) {
      final int b = payload[p++];
      r |= (b & 0x7f) << s;
      if (b < 0x80) return r;
      s += 7;
    }
  }

  while (p < payload.length) {
    switch (v()) {
      case 0x08:
        exitCode = v();
      case 0x12:
        final int n = v();
        output = utf8.decode(payload.sublist(p, p + n));
        p += n;
      case 0x18:
        requestId = v();
      default:
        throw StateError('unexpected WorkResponse field');
    }
  }
  return (exitCode, output, requestId);
}
