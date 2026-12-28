// Unit tests for the shared worker-protocol and staged-source plumbing in
// `lib/worker_protocol.dart` and `lib/worker_tool_fs.dart`: the single copy
// every build-action runner now shares. The expectations pin the exact
// behaviour the per-tool copies had (param-file variants, normalization,
// digests, protobuf framing, pruning), so a regression here means a
// behaviour change in a tool.

import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:rules_dart_worker/worker_tool_fs.dart';
import 'package:test/test.dart';

late Directory _tmp;

void main() {
  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('worker_protocol_test.');
  });

  tearDown(() {
    _tmp.deleteSync(recursive: true);
  });

  group('expandParamFiles', () {
    test('passes arguments without @ through untouched', () {
      expect(expandParamFiles(['a', '--b=c', '', '-@']), [
        'a',
        '--b=c',
        '',
        '-@',
      ]);
    });

    test('strict mode expands lines and keeps empty ones', () {
      final param = File('${_tmp.path}/args.txt')
        ..writeAsStringSync('a\n\nb\n');
      expect(expandParamFiles(['@${param.path}', 'c']), ['a', '', 'b', 'c']);
    });

    test('strict mode throws for a missing file', () {
      expect(
        () => expandParamFiles(['@${_tmp.path}/no-such-file.txt']),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('skipEmptyLines drops blank lines', () {
      final param = File('${_tmp.path}/args.txt')
        ..writeAsStringSync('a\n\nb\n');
      expect(expandParamFiles(['@${param.path}'], skipEmptyLines: true), [
        'a',
        'b',
      ]);
    });

    test('keepMissingArg keeps missing paths and a bare @', () {
      final param = File('${_tmp.path}/args.txt')..writeAsStringSync('a\n');
      expect(
        expandParamFiles([
          '@${_tmp.path}/no-such-file.txt',
          '@',
          '@${param.path}',
        ], keepMissingArg: true),
        ['@${_tmp.path}/no-such-file.txt', '@', 'a'],
      );
    });
  });

  group('normalizePath', () {
    test('leaves normalized relatives alone', () {
      for (final path in ['a', 'a/b', 'a/b/c.dart', 'a..b', 'a/.../b']) {
        expect(normalizePath(path), path, reason: path);
      }
    });

    test('resolves dot segments and duplicate slashes', () {
      expect(
        {
          for (final path in [
            '',
            '.',
            './a',
            'a/./b',
            'a/../b',
            '../a',
            'a/../../b',
            '/a//b/',
            '/',
          ])
            path: normalizePath(path),
        },
        {
          '': '.',
          '.': '.',
          './a': 'a',
          'a/./b': 'a/b',
          'a/../b': 'b',
          '../a': '../a',
          'a/../../b': '../b',
          '/a//b/': '/a/b',
          '/': '/',
        },
      );
    });

    test('unifies backslashes and keeps drive prefixes', () {
      expect(normalizePath(r'a\b'), 'a/b');
      expect(normalizePath('C:/a/../b'), 'C:/b');
      expect(normalizePath(r'C:\a\b'), 'C:/a/b');
      expect(normalizePath('..'), '..');
    });
  });

  group('sha256Of', () {
    test('matches the standard vectors, including a two-block input', () {
      expect(
        _hexOf(''),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca'
        '495991b7852b855',
      );
      expect(
        _hexOf('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9c'
        'b410ff61f20015ad',
      );
      expect(
        _hexOf('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
    });

    test('is right for every length around the ends of the blocks', () {
      // The digest of the digests, as Python's hashlib gives it.
      final digests = BytesBuilder();
      for (var n = 0; n <= 200; n++) {
        digests.add(
          sha256Of(
            Uint8List.fromList([
              for (var i = 0; i < n; i++) (i * 7 + n * 13) & 0xff,
            ]),
          ),
        );
      }
      expect(
        [
          for (final int b in sha256Of(digests.toBytes()))
            b.toRadixString(16).padLeft(2, '0'),
        ].join(),
        '703892042c6d867d7804448af2e72a02'
        'a005ec9668b486a33c66974b6e5f8444',
      );
    });

    test('matches the standard vector of a million bytes', () {
      expect(
        _hexOf('a' * 1000000),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      );
    });

    test('matches package:crypto, from 0 bytes to some megabytes', () {
      final random = Random(1);
      final data = Uint8List.fromList([
        for (var i = 0; i < 3 << 20; i++) random.nextInt(256),
      ]);
      final lengths = <int>[
        for (var length = 0; length <= 300; length++) length,
        for (var i = 0; i < 40; i++) random.nextInt(512 << i % 13),
        data.length - 7,
      ];
      for (final length in lengths) {
        // A view into a larger buffer, at odd offsets too.
        for (final int offset in {0, length % 7}) {
          final bytes = Uint8List.sublistView(data, offset, offset + length);
          expect(
            sha256Of(bytes),
            sha256.convert(bytes).bytes,
            reason: '$length bytes at $offset',
          );
        }
      }
    });
  });

  group('blake3Of', () {
    test('matches the official vectors, around the ends of blocks and chunks', () {
      // https://github.com/BLAKE3-team/BLAKE3, test_vectors.json.
      const vectors = {
        0: 'af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262',
        1: '2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213',
        63: 'e9bc37a594daad83be9470df7f7b3798297c3d834ce80ba85d6e207627b7db7b',
        64: '4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98',
        65: 'de1e5fa0be70df6d2be8fffd0e99ceaa8eb6e8c93a63f2d8d1c30ecb6b263dee',
        1023:
            '10108970eeda3eb932baac1428c7a2163b0e924c9a9e25b35bba72b28f70bd11',
        1024:
            '42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7',
        1025:
            'd00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444',
        2048:
            'e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a',
        2049:
            '5f4d72f40d7a5f82b15ca2b2e44b1de3c2ef86c426c95c1af0b6879522563030',
        3072:
            'b98cb0ff3623be03326b373de6b9095218513e64f1ee2edd2525c7ad1e5cffd2',
        3073:
            '7124b49501012f81cc7f11ca069ec9226cecb8a2c850cfe644e327d22d3e1cd3',
        5121:
            '628bd2cb2004694adaab7bbd778a25df25c47b9d4155a55f8fbd79f2fe154cff',
        31744:
            '62b6960e1a44bcc1eb1a611a8d6235b6b4b78f32e7abc4fb4c6cdcce94895c47',
        102400:
            'bc3e3d41a1146b069abffad3c0d44860cf664390afce4d9661f7902e7943e085',
      };
      for (final MapEntry(key: int length, value: String hex)
          in vectors.entries) {
        // In a larger buffer, at an odd offset too.
        for (final offset in [0, 3]) {
          final buffer = Uint8List(offset + length + 5);
          final bytes = Uint8List.sublistView(buffer, offset, offset + length);
          for (var i = 0; i < length; i++) {
            bytes[i] = i % 251;
          }
          expect(
            blake3Of(bytes),
            sentDigest(utf8.encode(hex)),
            reason: '$length',
          );
        }
      }
    });
  });

  test('sentDigest reads 64 hexadecimal digits and nothing else', () {
    final String hex = '0f' * 32;
    expect(sentDigest(utf8.encode(hex)), Uint8List(32)..fillRange(0, 32, 15));
    expect(sentDigest(null), isNull);
    expect(sentDigest(Uint8List(0)), isNull);
    expect(sentDigest(Uint8List(32)), isNull);
    expect(sentDigest(utf8.encode('0g' * 32)), isNull);
    expect(sentDigest(utf8.encode('${hex}0f')), isNull);
  });

  group('isAsSent', () {
    final Uint8List bytes = utf8.encode('abc');
    const digest =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

    test('is true for the SHA-256 of the bytes, as text', () {
      expect(isAsSent(utf8.encode(digest), bytes), isTrue);
    });

    test('is false for another digest, and for what is none', () {
      for (final String sent in [
        '',
        digest.substring(1),
        '${digest}0',
        digest.replaceFirst('b', 'c'),
        '${digest.substring(0, 63)}e',
        '${digest.substring(0, 62)}bd',
        'x' * 64,
      ]) {
        expect(isAsSent(utf8.encode(sent), bytes), isFalse, reason: sent);
      }
      expect(isAsSent(null, bytes), isFalse);
      expect(isAsSent(sha256Of(bytes), bytes), isFalse);
    });

    test('takes both functions in any order, whatever was late before', () {
      final Uint8List sha = utf8.encode(digest);
      final Uint8List blake = utf8.encode(
        '6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85',
      );
      final Uint8List saved = utf8.encode('ab');
      for (final sent in [sha, blake, blake, sha, sha, blake, sha]) {
        expect(isAsSent(sent, saved), isFalse);
        expect(isAsSent(sent, bytes), isTrue);
        expect(isAsSent(sent, saved), isFalse);
      }
    });
  });

  group('isOutputAsSent', () {
    const path = 'bazel-out/bin/a.kmod/k.dill';
    final Uint8List old = utf8.encode('old');
    final Uint8List text = utf8.encode('new');
    final Uint8List oldSent = utf8.encode(_hexOf('old'));
    final wrongDigest = Uint8List(64);
    late Directory before;
    late File file;

    setUp(() {
      before = Directory.current;
      Directory.current = _tmp;
      file = File(path)
        ..createSync(recursive: true)
        ..writeAsBytesSync(old);
      _leaveWholeSecond(file);
    });
    tearDown(() => Directory.current = before);

    // Times are given to the rule, not waited for.
    DateTime after(int milliseconds) {
      final FileStat stat = file.statSync();
      final DateTime last = stat.modified.isAfter(stat.changed)
          ? stat.modified
          : stat.changed;
      return last.add(Duration(milliseconds: milliseconds));
    }

    test('believes a file that was written before the request', () {
      final DateTime arrival = after(1000);
      expect(isOutputAsSent(path, oldSent, old, arrival), isTrue);
      // It does not even look at the bytes.
      expect(isOutputAsSent(path, wrongDigest, old, arrival), isTrue);
    });

    test('hashes one that was written just before it', () {
      final DateTime arrival = after(10);
      expect(isOutputAsSent(path, oldSent, old, arrival), isTrue);
      expect(isOutputAsSent(path, wrongDigest, old, arrival), isFalse);
    });

    test('hashes one that was moved there with an old write time', () {
      file.setLastModifiedSync(
        DateTime(2020).add(const Duration(milliseconds: 500)),
      );
      final DateTime arrival = after(0);
      expect(isOutputAsSent(path, oldSent, old, arrival), isTrue);
      // Windows tells no time of the move.
      final bool isBelieved = Platform.isWindows;
      expect(isOutputAsSent(path, wrongDigest, old, arrival), isBelieved);
    });

    test('hashes one with a time of whole seconds', () {
      final whole = DateTime(2020);
      file.setLastModifiedSync(whole);
      final arrival = DateTime(3000);
      expect(isOutputAsSent(path, wrongDigest, old, arrival), isFalse);
      file.setLastModifiedSync(whole.add(const Duration(milliseconds: 500)));
      _leaveWholeSecond(file, change: false);
      expect(isOutputAsSent(path, wrongDigest, old, arrival), isTrue);
    });

    for (final (String how, void Function(File from) bring) in _ways) {
      test('in a sandbox, hashes a late one with an old time, $how', () {
        // It was made long before the worker's sandbox.
        final made = File('elsewhere/k.dill')
          ..createSync(recursive: true)
          ..writeAsBytesSync(text)
          ..setLastModifiedSync(
            DateTime(2020).add(const Duration(milliseconds: 500)),
          );
        sleep(const Duration(milliseconds: 100));
        final sandbox = WorkerSandbox.at(Directory('sandbox')..createSync());
        final DateTime first = sandbox.sentAfter!;
        file.deleteSync();
        bring(made);
        expect(file.readAsBytesSync(), text);
        expect(file.statSync().modified.year, 2020);
        expect(isOutputAsSent(path, wrongDigest, text, first), isFalse);
        sandbox.answering(DateTime.now());
        file.deleteSync();
        made
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(text)
          ..setLastModifiedSync(
            DateTime(2020).add(const Duration(milliseconds: 500)),
          );
        bring(made);
        final DateTime next = sandbox.sentAfter!;
        expect(isOutputAsSent(path, wrongDigest, text, next), isFalse);
      });
    }

    test('sees one that was written again before the read', () {
      final DateTime arrival = after(0);
      file.writeAsBytesSync(text);
      final Uint8List read = file.readAsBytesSync();
      expect(isOutputAsSent(path, oldSent, read, arrival), isFalse);
    });

    test('hashes one that was written again after the read', () {
      final DateTime arrival = after(0);
      final Uint8List read = file.readAsBytesSync();
      file.writeAsBytesSync(text);
      expect(isOutputAsSent(path, oldSent, read, arrival), isTrue);
      expect(isOutputAsSent(path, wrongDigest, read, arrival), isFalse);
    });

    test('takes no notice of one that is written again afterwards', () {
      final DateTime arrival = after(1000);
      final Uint8List read = file.readAsBytesSync();
      expect(isOutputAsSent(path, oldSent, read, arrival), isTrue);
      // What was read is still what Bazel sent.
      file.writeAsBytesSync(text);
      expect(read, old);
    });

    test('hashes one that is gone after the read', () {
      final DateTime arrival = after(1000);
      file.deleteSync();
      expect(isOutputAsSent(path, oldSent, old, arrival), isTrue);
      expect(isOutputAsSent(path, wrongDigest, old, arrival), isFalse);
    });

    test('hashes every file elsewhere', () {
      Directory('lib/bazel-out').createSync(recursive: true);
      for (final String elsewhere in ['lib/bazel-out/a', file.absolute.path]) {
        File(elsewhere).writeAsBytesSync(old);
        final arrival = DateTime(3000);
        expect(isOutputAsSent(elsewhere, oldSent, old, arrival), isTrue);
        expect(isOutputAsSent(elsewhere, wrongDigest, old, arrival), isFalse);
      }
    });
  });

  test('a file looks less than 20 ms older than it is', () {
    // What [isTimely] leaves between a file and a request.
    final file = File(p.join(_tmp.path, 'a'));
    Duration most = Duration.zero;
    for (var i = 0; i < 2000; i++) {
      final before = DateTime.now();
      file.writeAsStringSync('$i');
      final FileStat stat = file.statSync();
      for (final DateTime time in [
        stat.modified,
        if (!Platform.isWindows) stat.changed,
      ]) {
        final Duration older = before.difference(time);
        if (older > most) most = older;
      }
    }
    printOnFailure('$most');
    stdout.writeln(
      'A file looks up to ${most.inMicroseconds} us older than it is.',
    );
    expect(most, lessThan(const Duration(milliseconds: 20)));
  });

  group('WorkerSandbox', () {
    test('is none in the folder where Bazel starts other workers', () {
      final sandbox = WorkerSandbox.at(
        Directory(p.join(_tmp.path, 'execroot', '_main')),
      );
      expect(sandbox.sentAfter, isNull);
      sandbox.answering(DateTime(2026));
      expect(sandbox.sentAfter, isNull);
    });

    test('is any other folder, from when it was made', () {
      final folder = Directory(
        p.join(_tmp.path, 'bazel-workers', 'worker-1-DartKernel', '_main'),
      )..createSync(recursive: true);
      final sandbox = WorkerSandbox.at(folder);
      final answer = DateTime(2026);
      if (Platform.isWindows) {
        // Before every file, also after an answer.
        final longAgo = DateTime.fromMillisecondsSinceEpoch(0);
        expect(sandbox.sentAfter, longAgo);
        sandbox.answering(answer);
        expect(sandbox.sentAfter, longAgo);
        return;
      }
      expect(sandbox.sentAfter, folder.statSync().modified);
      sandbox.answering(answer);
      expect(sandbox.sentAfter, answer);
    });
  });

  group('Arrivals', () {
    final started = DateTime(2026);
    DateTime at(int ms) => started.add(Duration(milliseconds: ms));

    test('takes the first request to have come at the start', () {
      final arrivals = Arrivals(started);
      expect(arrivals.seen(at(5000)), started);
      expect(arrivals.seen(at(5010)), started);
      expect(arrivals.seen(at(5030)), at(5030));
    });

    test('takes one seen during some work to have come at its begin', () {
      final arrivals = Arrivals(started)..seen(at(0));
      arrivals.begin(at(1000));
      expect(arrivals.seen(at(4000)), at(1000));
      arrivals.end(at(5000));
      expect(arrivals.seen(at(5010)), at(1000));
      expect(arrivals.seen(at(5020)), at(5020));
    });

    test('takes work without a pause as one', () {
      final arrivals = Arrivals(started)
        ..seen(at(0))
        ..begin(at(1000))
        ..end(at(2000))
        ..begin(at(2001))
        ..end(at(3000));
      // It may have waited since the first of them.
      expect(arrivals.seen(at(3001)), at(1000));
      arrivals
        ..begin(at(4000))
        ..end(at(5000));
      expect(arrivals.seen(at(5001)), at(4000));
    });

    test('takes work side by side as one', () {
      final arrivals = Arrivals(started)
        ..seen(at(0))
        ..begin(at(1000))
        ..begin(at(2000))
        ..end(at(3000));
      expect(arrivals.seen(at(4000)), at(1000));
      arrivals.end(at(5000));
      expect(arrivals.seen(at(5001)), at(1000));
      expect(arrivals.seen(at(6000)), at(6000));
    });
  });

  group('worker codec', () {
    test('round-trips arguments, inputs, and the request id', () {
      final Uint8List payload = _encodeRequest(
        arguments: ['--a', 'b c'],
        inputs: {
          'in/a.dart': [1, 2, 3],
          'out/b.dart': <int>[],
        },
        requestId: 7,
      );
      final request = WorkerRequest.read(payload);
      expect(request.arguments, ['--a', 'b c']);
      expect(request.requestId, 7);
      expect(request.cancel, isFalse);
      expect(request.inputs.keys.toSet(), {'in/a.dart', 'out/b.dart'});
      expect(request.inputs['in/a.dart'], [1, 2, 3]);
      expect(request.inputs['out/b.dart'], isEmpty);
    });

    test('defaults an empty payload', () {
      final request = WorkerRequest.read(Uint8List(0));
      expect(request.arguments, isEmpty);
      expect(request.inputs, isEmpty);
      expect(request.requestId, 0);
      expect(request.cancel, isFalse);
    });

    test('reads cancel and skips unknown fields of every shape', () {
      final body = WorkerWriter();
      _writeString(body, 1, 'go');
      body
        ..varint((9 << 3) | 0)
        ..varint(42);
      final fixed32 = WorkerWriter()
        ..varint((10 << 3) | 5)
        ..raw([9, 9, 9, 9]);
      body.raw(fixed32.takeBytes());
      final fixed64 = WorkerWriter()
        ..varint((11 << 3) | 1)
        ..raw([8, 8, 8, 8, 8, 8, 8, 8]);
      body.raw(fixed64.takeBytes());
      _writeString(body, 12, 'skip me');
      body
        ..varint((4 << 3) | 0)
        ..varint(1);
      final request = WorkerRequest.read(body.takeBytes(), copyDigests: false);
      expect(request.arguments, ['go']);
      expect(request.cancel, isTrue);
    });

    test('WorkerResponse round-trips exit code, output, and id', () {
      const response = WorkerResponse(
        exitCode: 1,
        output: 'boom ✓',
        requestId: 9,
      );
      final Map<int, List<List<int>>> fields = _decodeFields(
        _deframe(response.write()),
      );
      expect(fields[1]!.single, [1]);
      expect(utf8.decode(fields[2]!.single), 'boom ✓');
      expect(fields[3]!.single, [9]);
    });

    test('an empty WorkerResponse writes a single zero byte', () {
      const response = WorkerResponse(exitCode: 0, output: '', requestId: 0);
      expect(response.write(), [0]);
    });
  });

  group('WorkerReader and WorkerWriter', () {
    test('round-trips varints across byte-width boundaries', () {
      const List<int> values = [0, 1, 127, 128, 300, 1 << 28, (1 << 32) - 1];
      final writer = WorkerWriter();
      for (final value in values) {
        writer.varint(value);
      }
      final reader = WorkerReader(writer.takeBytes());
      for (final value in values) {
        expect(reader.varint(), value);
      }
      expect(reader.isDone, isTrue);
    });

    test('a read past the end raises a FormatException', () {
      expect(
        () => WorkerReader(Uint8List.fromList([0x80])).varint(),
        throwsFormatException,
      );
      expect(
        () => WorkerReader(Uint8List.fromList([0x05, 0x01])).bytes(),
        throwsFormatException,
      );
      expect(() => WorkerReader(Uint8List(0)).skip(1), throwsFormatException);
    });
  });

  group('WorkerFrames', _workerFramesTests);

  group('staged-source pruning', () {
    test('pruneUnlistedUnder keeps listed files and leaves dirs', () {
      final src = Directory('${_tmp.path}/src')..createSync(recursive: true);
      Directory('${src.path}/sub').createSync();
      final keep = File('${src.path}/keep.dart')..writeAsStringSync('');
      final drop = File('${src.path}/drop.dart')..writeAsStringSync('');
      final nested = File('${src.path}/sub/nested.dart')..writeAsStringSync('');
      pruneUnlistedUnder(src.path, {p.normalize(keep.absolute.path)});
      expect(keep.existsSync(), isTrue);
      expect(drop.existsSync(), isFalse);
      expect(nested.existsSync(), isFalse);
      expect(Directory('${src.path}/sub').existsSync(), isTrue);
    });

    test('pruneStagedSrcFiles without a manifest deletes nothing', () {
      final project = Directory('${_tmp.path}/proj')..createSync();
      final src = Directory('${project.path}/src')..createSync();
      final kept = File('${src.path}/a.dart')..writeAsStringSync('');
      expect(pruneStagedSrcFiles(project.path), isNull);
      expect(kept.existsSync(), isTrue);
    });

    test('pruneStagedSrcFiles prunes orphans outside the manifest', () {
      final project = Directory('${_tmp.path}/proj')..createSync();
      final src = Directory('${project.path}/src')..createSync();
      Directory('${project.path}/.dart_tool').createSync();
      File('${project.path}/.dart_tool/src_manifest.txt')
          .writeAsStringSync('keep.dart\n');
      final keep = File('${src.path}/keep.dart')..writeAsStringSync('');
      final drop = File('${src.path}/drop.dart')..writeAsStringSync('');
      final Set<String>? allowed = pruneStagedSrcFiles(project.path);
      expect(allowed, {p.normalize(keep.absolute.path)});
      expect(keep.existsSync(), isTrue);
      expect(drop.existsSync(), isFalse);
    });

    test('pruneStagedSrcFiles prunes sibling extpkgs for .proj trees', () {
      final project = Directory('${_tmp.path}/x.proj')..createSync();
      Directory('${project.path}/.dart_tool').createSync();
      File('${project.path}/.dart_tool/extpkgs_manifest.txt')
          .writeAsStringSync('keep.dart\n');
      final ext = Directory('${_tmp.path}/x.extpkgs')..createSync();
      final keep = File('${ext.path}/keep.dart')..writeAsStringSync('');
      final drop = File('${ext.path}/drop.dart')..writeAsStringSync('');
      pruneStagedSrcFiles(project.path);
      expect(keep.existsSync(), isTrue);
      expect(drop.existsSync(), isFalse);
    });
  });
}

void _workerFramesTests() {
  test('reassembles frames split across chunks and joined chunks', () async {
    final Uint8List first = _encodeRequest(arguments: ['a'], requestId: 1);
    final Uint8List second = _encodeRequest(arguments: ['b'], requestId: 2);
    final List<int> joined = [..._frame(first), ..._frame(second)];
    final List<List<int>> chunks = [
      joined.sublist(0, 2),
      joined.sublist(2, first.length + 3),
      joined.sublist(first.length + 3),
    ];
    final frames = WorkerFrames(Stream.fromIterable(chunks));
    expect(await frames.toList(), [first, second]);
  });

  test(
    'handles empty frames, split multi-byte varints, and large payloads',
    () async {
      final large = Uint8List.fromList(
        List<int>.generate(100000, (int i) => i & 0xff),
      );
      final Uint8List framedLarge = _frame(large);
      final chunks = <List<int>>[
        const <int>[],
        const <int>[0],
        [framedLarge[0]],
        [framedLarge[1]],
        [framedLarge[2]],
      ];
      for (var off = 3; off < framedLarge.length; off += 4096) {
        final int end = off + 4096 < framedLarge.length
            ? off + 4096
            : framedLarge.length;
        chunks.add(framedLarge.sublist(off, end));
      }
      chunks.add(const <int>[0]);
      final List<Uint8List> out = await WorkerFrames(
        Stream.fromIterable(chunks),
      ).toList();
      expect(out, hasLength(3));
      expect(out[0], isEmpty);
      expect(out[1], large);
      expect(out[2], isEmpty);
    },
  );
}

String _hexOf(String input) {
  final Uint8List digest = sha256Of(Uint8List.fromList(utf8.encode(input)));
  return digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

void _writeString(WorkerWriter writer, int field, String value) {
  final Uint8List bytes = utf8.encode(value);
  writer
    ..varint((field << 3) | 2)
    ..varint(bytes.length)
    ..raw(bytes);
}

Uint8List _encodeRequest({
  List<String> arguments = const [],
  Map<String, List<int>> inputs = const {},
  int requestId = 0,
}) {
  final body = WorkerWriter();
  for (final arg in arguments) {
    _writeString(body, 1, arg);
  }
  for (final MapEntry<String, List<int>> entry in inputs.entries) {
    final nested = WorkerWriter();
    _writeString(nested, 1, entry.key);
    nested
      ..varint((2 << 3) | 2)
      ..varint(entry.value.length)
      ..raw(entry.value);
    final Uint8List payload = nested.takeBytes();
    body
      ..varint((2 << 3) | 2)
      ..varint(payload.length)
      ..raw(payload);
  }
  if (requestId != 0) {
    body
      ..varint((3 << 3) | 0)
      ..varint(requestId);
  }
  return body.takeBytes();
}

Uint8List _frame(Uint8List payload) {
  final frame = WorkerWriter()
    ..varint(payload.length)
    ..raw(payload);
  return frame.takeBytes();
}

Uint8List _deframe(Uint8List frame) {
  final int length = WorkerReader(frame).varint();
  // The payload is the frame's tail; the length prefix heads it.
  return Uint8List.fromList(
    Uint8List.sublistView(frame, frame.length - length),
  );
}

Map<int, List<List<int>>> _decodeFields(Uint8List payload) {
  final fields = <int, List<List<int>>>{};
  final reader = WorkerReader(payload);
  while (!reader.isDone) {
    final int tag = reader.varint();
    final int field = tag >> 3;
    if ((tag & 7) == 0) {
      fields.putIfAbsent(field, () => <List<int>>[]).add([reader.varint()]);
    } else {
      fields.putIfAbsent(field, () => <List<int>>[]).add(reader.bytes());
    }
  }
  return fields;
}

/// Writes [file] again until its times have a fraction of a second, as the
/// rule for whole seconds is a case of its own.
void _leaveWholeSecond(File file, {bool change = true}) {
  while (true) {
    final FileStat stat = file.statSync();
    if (stat.modified.millisecond != 0 &&
        (Platform.isWindows || stat.changed.millisecond != 0)) {
      return;
    }
    sleep(const Duration(milliseconds: 3));
    if (change) {
      file.writeAsBytesSync(file.readAsBytesSync());
    } else {
      file.setLastModifiedSync(stat.modified);
    }
  }
}

/// How an old file can come to its place late.
final List<(String, void Function(File from))> _ways = [
  ('moved there', (from) => from.renameSync('bazel-out/bin/a.kmod/k.dill')),
  (
    'copied there with its time',
    (from) => from
        .copySync('bazel-out/bin/a.kmod/k.dill')
        .setLastModifiedSync(from.lastModifiedSync()),
  ),
  if (!Platform.isWindows)
    (
      'linked there',
      (from) {
        final ProcessResult result = Process.runSync('ln', [
          from.path,
          'bazel-out/bin/a.kmod/k.dill',
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      },
    ),
];
