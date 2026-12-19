import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'pub_scan.dart' as scan;

/// Unit test for the pub archive header scanner (`pub_scan.dart`).
///
/// Drives [scan.scanArchiveVerdict] — the same code the AOT-compiled
/// `dart_pub_scanner` executable runs — over archives built inline, so the
/// tar-shape half of the scan (ustar `prefix`, GNU `L`/`K`, pax `x`/`g`,
/// octal sizes, gzip framing) and the per-entry policy are covered without
/// downloading anything. The Starlark diagnostics are covered by
/// `//dart/tests:pub_archive_scan_test`.
List<int> _put(List<int> header, int offset, String text, int length) {
  final Uint8List raw = latin1.encode(text);
  final int n = raw.length < length ? raw.length : length;
  header.setRange(offset, offset + n, raw);
  return header;
}

String _octal(int v, int width) => v.toRadixString(8).padLeft(width, '0');

List<int> _header(
  String name,
  String typeflag, {
  String linkname = '',
  int size = 0,
  String prefix = '',
}) {
  final h = List<int>.filled(512, 0);
  _put(h, 0, name, 100);
  _put(h, 124, '${_octal(size, 11)}\x00', 12);
  h[156] = typeflag.codeUnitAt(0);
  _put(h, 157, linkname, 100);
  _put(h, 257, 'ustar', 6);
  _put(h, 345, prefix, 155);
  var sum = 0;
  for (var i = 0; i < 512; i++) {
    sum += (i >= 148 && i < 156) ? 32 : h[i];
  }
  _put(h, 148, '${_octal(sum, 6)}\x00 ', 8);
  return h;
}

List<int> _entry(
  String name,
  String typeflag, {
  String linkname = '',
  List<int>? data,
  String prefix = '',
}) {
  final List<int> body = data ?? <int>[];
  final out = <int>[
    ..._header(
      name,
      typeflag,
      linkname: linkname,
      size: body.length,
      prefix: prefix,
    ),
    ...body,
  ];
  return [...out, ...List<int>.filled((-body.length) % 512, 0)];
}

List<int> _tar(List<List<int>> entries) => [
  ...entries.expand((e) => e),
  ...List<int>.filled(1024, 0),
];

String _paxRecord(String key, String value) {
  final kv = '$key=$value\n';
  int len = kv.length + 2;
  for (;;) {
    final int next = kv.length + len.toString().length + 1;
    if (next == len) return '$len $kv';
    len = next;
  }
}

List<int> _pax(List<List<int>> entries, String records) =>
    _tar([_entry('pax', 'x', data: latin1.encode(records)), ...entries]);

List<int> _gz(List<int> tar) => GZipCodec().encode(tar);

/// CRC-32, the checksum a gzip trailer carries and whose low 16 bits an
/// `FHCRC` header carries. Computed bitwise so the test never shares the
/// scanner's lookup table.
int _crc32Of(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c ^= b;
    for (var i = 0; i < 8; i++) {
      c = (c & 1) != 0 ? (c >>> 1) ^ 0xEDB88320 : c >>> 1;
    }
  }
  return ~c & 0xFFFFFFFF;
}

/// A hand-built RFC 1952 member header. A non-null [extra] sets `FEXTRA` (its
/// length goes in `XLEN`), a non-null [name] sets `FNAME`, a non-null
/// [comment] sets `FCOMMENT`, and [hcrc] appends the header CRC16. The CRC16
/// covers every header byte before it, `XLEN` included.
List<int> _gzHeader({
  List<int>? extra,
  String? name,
  String? comment,
  bool hcrc = false,
  bool corruptHcrc = false,
}) {
  var flg = 0;
  if (extra != null) flg |= 4;
  if (name != null) flg |= 8;
  if (comment != null) flg |= 16;
  if (hcrc) flg |= 2;
  final header = <int>[31, 139, 8, flg, 0, 0, 0, 0, 0, 3];
  if (extra != null) {
    header
      ..add(extra.length & 0xFF)
      ..add((extra.length >> 8) & 0xFF)
      ..addAll(extra);
  }
  if (name != null) header.addAll(<int>[...latin1.encode(name), 0]);
  if (comment != null) header.addAll(<int>[...latin1.encode(comment), 0]);
  if (hcrc) {
    final int crc16 = (_crc32Of(header) + (corruptHcrc ? 1 : 0)) & 0xFFFF;
    header
      ..add(crc16 & 0xFF)
      ..add((crc16 >> 8) & 0xFF);
  }
  return header;
}

/// A gzip member with [header] in place of the 10-byte header [GZipCodec]
/// wrote around [gz]'s deflate body and trailer. The body and trailer do not
/// depend on the header, so they stay valid.
List<int> _gzWithHeader(List<int> gz, List<int> header) => <int>[
  ...header,
  ...gz.sublist(10),
];

Map<String, Object?> _verdict(List<int> archive) =>
    scan.scanArchiveVerdict(archive);

Future<Map<String, Object?>> _verdictChunked(
  List<int> archive,
  int chunkSize,
) => scan.scanArchiveChunked(archive, chunkSize);

Future<Map<String, Object?>> _verdictFile(
  Directory dir,
  String name,
  List<int> archive,
) async {
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(archive);
  return scan.scanArchiveFile(file.path);
}

Future<void> _expectMatchesAll(
  Directory dir,
  String name,
  List<int> archive,
  Map<String, Object?> expected,
) async {
  expect(_verdict(archive), expected);
  expect(await _verdictChunked(archive, 7), expected);
  expect(await _verdictChunked(archive, 1), expected);
  final chunks = <List<int>>[archive];
  expect(await scan.scanArchiveChunks(chunks), expected);
  expect(await _verdictFile(dir, name, archive), expected);
}

void _expectOk(List<int> archive) {
  expect(_verdict(archive), {'ok': true});
}

void _expectRefusal(
  List<int> archive,
  String kind,
  String path,
  String target,
) {
  expect(_verdict(archive), {
    'refusal': {'kind': kind, 'path': path, 'target': target},
  });
}

void _expectUnscannable(List<int> archive, String detail) {
  expect(_verdict(archive), {'unscannable': detail});
}

List<int> _file(String name, {String prefix = ''}) =>
    _entry(name, '0', data: [1, 2, 3], prefix: prefix);

/// A battery of archives covering every verdict shape: clean gzipped and
/// plain tars, each refusal kind, each truncation shape, and the gzip
/// framing variants (multi-member, trailing padding, trailing junk).
List<List<int>> _battery() => [
  _gz(_tar([_file('lib/a.dart')])),
  _tar([_file('lib/a.dart')]),
  _gz(_tar([_entry('lib/evil.dart', '1', linkname: '../outside.txt')])),
  _gz(_tar([_entry('lib/evil.dart', '2', linkname: '/etc/passwd')])),
  _gz(_tar([_file('/abs.dart')])),
  _gz(
    _tar([
      _entry('././@LongLink', 'L', data: [...latin1.encode('lib/ok.dart'), 0]),
      _file('lib/short.dart'),
    ]),
  ),
  _gz(_pax([_file('lib/a.dart')], _paxRecord('path', 'lib/pax.dart'))),
  _gz(_tar([_entry('lib/a.dart', 'Z')])),
  _gz(_tar([_file('lib/a.dart'), _file('lib/b.dart')])),
  [
    ..._gz(_tar([_file('lib/a.dart')])),
    ..._gz(_tar([_file('lib/b.dart')])),
  ],
  _gzWithHeader(
    _gz(_tar([_file('lib/a.dart')])),
    _gzHeader(extra: [1, 2, 3, 4], hcrc: true),
  ),
  [
    ..._gz(_tar([_file('lib/a.dart')])),
    ...List<int>.filled(100, 0),
  ],
  [
    ..._gz(_tar([_file('lib/a.dart')])),
    1,
    2,
    3,
  ],
  _header('lib/a.dart', '0', size: 100),
  [1, 2, 3],
  <int>[],
  _gz(
    _tar([
      _file('lib/a.dart'),
      _entry('lib/big.dart', '0', data: List<int>.filled(200000, 7)),
      _entry('lib/evil.dart', '1', linkname: 'lib/a.dart'),
    ]),
  ),
];

void main() {
  group('clean archives scan clean', () {
    test('a plain file entry', () {
      _expectOk(_gz(_tar([_file('lib/a.dart')])));
    });
    test('an in-package symlink', () {
      _expectOk(_gz(_tar([_entry('lib/b.dart', '2', linkname: 'a.dart')])));
    });
    test('a directory entry', () {
      _expectOk(_gz(_tar([_entry('lib/', '5')])));
    });
    test('a ustar prefix join', () {
      _expectOk(_gz(_tar([_file('lib/a.dart', prefix: 'pkg')])));
    });
    test('a GNU long name', () {
      final long = 'lib/${'a' * 112}.dart';
      _expectOk(
        _gz(
          _tar([
            _entry('././@LongLink', 'L', data: [...latin1.encode(long), 0]),
            _file('lib/short.dart'),
          ]),
        ),
      );
    });
    test('a pax path override', () {
      _expectOk(
        _gz(
          _pax([_file('lib/ignored.dart')], _paxRecord('path', 'lib/pax.dart')),
        ),
      );
    });
    test('a plain tar without gzip framing', () {
      _expectOk(_tar([_file('lib/a.dart')]));
    });
    test('a device entry', () {
      _expectOk(_gz(_tar([_entry('dev/null', '3')])));
    });
    test('a path starting with ./', () {
      _expectOk(_gz(_tar([_file('./lib/ok.dart')])));
    });
    test('a path that climbs and comes back', () {
      _expectOk(_gz(_tar([_file('lib/../lib/ok.dart')])));
    });
    test('a regular file whatever its link field holds', () {
      _expectOk(
        _gz(_tar([_entry('lib/a.dart', '0', linkname: '/etc/passwd')])),
      );
    });
  });

  group('hostile entries are refused', () {
    test('a hard link out of the package', () {
      _expectRefusal(
        _gz(_tar([_entry('lib/evil.dart', '1', linkname: '../outside.txt')])),
        'hard-link',
        'lib/evil.dart',
        '../outside.txt',
      );
    });
    test('a hard link inside the package', () {
      _expectRefusal(
        _gz(_tar([_entry('lib/evil.dart', '1', linkname: 'lib/ok.dart')])),
        'hard-link',
        'lib/evil.dart',
        'lib/ok.dart',
      );
    });
    test('an absolute symlink', () {
      _expectRefusal(
        _gz(_tar([_entry('lib/evil.dart', '2', linkname: '/etc/passwd')])),
        'symlink',
        'lib/evil.dart',
        '/etc/passwd',
      );
    });
    test('an escaping symlink', () {
      _expectRefusal(
        _gz(
          _tar([_entry('lib/evil.dart', '2', linkname: '../../outside.txt')]),
        ),
        'symlink',
        'lib/evil.dart',
        '../../outside.txt',
      );
    });
    test('a GNU long-link hostile target', () {
      _expectRefusal(
        _gz(
          _tar([
            _entry(
              '././@LongLink',
              'K',
              data: [...latin1.encode('../../x'), 0],
            ),
            _entry('lib/evil.dart', '2', linkname: 'ignored'),
          ]),
        ),
        'symlink',
        'lib/evil.dart',
        '../../x',
      );
    });
    test('a pax linkpath hostile target', () {
      _expectRefusal(
        _gz(
          _pax([
            _entry('lib/evil.dart', '2'),
          ], _paxRecord('linkpath', '../../x')),
        ),
        'symlink',
        'lib/evil.dart',
        '../../x',
      );
    });
    test('a pax global hostile target', () {
      final String records = _paxRecord('linkpath', '/etc/global');
      _expectRefusal(
        _gz(
          _tar([
            _entry('g', 'g', data: latin1.encode(records)),
            _entry('lib/evil.dart', '2'),
          ]),
        ),
        'symlink',
        'lib/evil.dart',
        '/etc/global',
      );
    });
    test('an absolute entry path', () {
      _expectRefusal(_gz(_tar([_file('/abs.dart')])), 'path', '/abs.dart', '');
    });
    test('a climbing entry path', () {
      _expectRefusal(
        _gz(_tar([_file('../outside.dart')])),
        'path',
        '../outside.dart',
        '',
      );
    });
    test('a mid-path climb', () {
      _expectRefusal(
        _gz(_tar([_file('lib/../../outside.dart')])),
        'path',
        'lib/../../outside.dart',
        '',
      );
    });
    test('a backslash climb', () {
      _expectRefusal(
        _gz(_tar([_file('..\\outside.dart')])),
        'path',
        '..\\outside.dart',
        '',
      );
    });
  });

  group('pax records are cut by their length prefix', () {
    // The fixture archives below are built byte by byte. Each one is a shape
    // an extractor that honours pax lengths reads differently from a scanner
    // that splits pax data on newlines, or a path an extractor would write
    // outside the extraction directory.
    const hiddenPrefix = '../../evil_d1\n';
    final hiddenPath = '$hiddenPrefix${_paxRecord('path', 'ok.txt')}';
    final hiddenLink = '../../evil\n${_paxRecord('linkpath', 'ok')}';
    final List<int> shiftedData = [
      ..._tar([
        _entry('x', 'x', data: latin1.encode(_paxRecord('size', '0'))),
        // The ustar size says 512, the pax size says 0: the next block is a
        // header, not data.
        _header('lib/a.dart', '0', size: 512),
        _header('../evil_size.txt', '0'),
      ]),
    ];
    // kind -> archive. Every one must be refused.
    final Map<String, (List<int>, String, String)> hostile = {
      'traversal with ..': (
        _tar([_file('../evil.txt')]),
        'path',
        '../evil.txt',
      ),
      'traversal in a directory entry': (
        _tar([_entry('../evil/', '5')]),
        'path',
        '../evil/',
      ),
      'absolute path': (
        _tar([_file('/etc/evil.txt')]),
        'path',
        '/etc/evil.txt',
      ),
      'ustar prefix climbing out': (
        _tar([_file('evil.txt', prefix: '../..')]),
        'path',
        '../../evil.txt',
      ),
      'GNU long name climbing out': (
        _tar([
          _entry(
            '././@LongLink',
            'L',
            data: [...latin1.encode('../../${'d' * 120}.txt'), 0],
          ),
          _file('short.txt'),
        ]),
        'path',
        '../../${'d' * 120}.txt',
      ),
      'hard link out of the root': (
        _tar([_entry('lib/h', '1', linkname: '../../secret')]),
        'hard-link',
        'lib/h',
      ),
      'hard link then a write through its name': (
        _tar([_entry('lib/h', '1', linkname: '../../secret'), _file('lib/h')]),
        'hard-link',
        'lib/h',
      ),
      'symlink out of the root then a write through it': (
        _tar([
          _entry('lib/link', '2', linkname: '../..'),
          _file('lib/link/pwned.txt'),
        ]),
        'symlink',
        'lib/link',
      ),
      'pax path climbing out': (
        _pax([_file('lib/a.dart')], _paxRecord('path', '../../evil.txt')),
        'path',
        '../../evil.txt',
      ),
      'pax global path climbing out': (
        _tar([
          _entry('g', 'g', data: latin1.encode(_paxRecord('path', '../g'))),
          _file('lib/a.dart'),
        ]),
        'path',
        '../g',
      ),
      'pax path value hiding a second path=': (
        _pax([_file('lib/a.dart')], _paxRecord('path', hiddenPath)),
        'path',
        hiddenPath,
      ),
      'pax linkpath value hiding a second linkpath=': (
        _pax([_entry('lib/l', '2')], _paxRecord('linkpath', hiddenLink)),
        'symlink',
        'lib/l',
      ),
      'pax linkpath on a symlink': (
        _pax([_entry('lib/l', '2')], _paxRecord('linkpath', '/etc/passwd')),
        'symlink',
        'lib/l',
      ),
      'pax linkpath on a hard link': (
        _pax([_entry('lib/h', '1')], _paxRecord('linkpath', '../../secret')),
        'hard-link',
        'lib/h',
      ),
      'pax size shifting the next header': (
        shiftedData,
        'path',
        '../evil_size.txt',
      ),
    };
    for (final MapEntry<String, (List<int>, String, String)> e
        in hostile.entries) {
      test('refuses ${e.key}', () async {
        final (List<int> tar, String kind, String path) = e.value;
        for (final List<int> archive in [tar, _gz(tar)]) {
          final Object? got = _verdict(archive)['refusal'];
          expect(
            got,
            isA<Map<String, Object?>>(),
            reason: '${_verdict(archive)}',
          );
          final refusal = got! as Map<String, Object?>;
          expect(refusal['kind'], kind);
          expect(refusal['path'], path);
          expect(await _verdictChunked(archive, 7), _verdict(archive));
        }
      });
    }

    final longName = 'lib/${'n' * 300}.dart';
    final String gitSha = 'a' * 40;
    final Map<String, List<int>> benign = {
      'a long path carried in a pax header': _pax([
        _file('lib/short.dart'),
      ], _paxRecord('path', longName)),
      'a long link target carried in a pax header': _pax([
        _entry('lib/l', '2'),
      ], _paxRecord('linkpath', 'n' * 300)),
      'a pax value holding a newline': _pax([
        _file('lib/a.dart'),
      ], _paxRecord('path', 'lib/a\nb.dart')),
      'a pax comment embedding a path= line': _pax([
        _file('lib/a.dart'),
      ], _paxRecord('comment', 'x\n${_paxRecord('path', '../../evil')}')),
      'a pax size that matches the data': _tar([
        _entry('x', 'x', data: latin1.encode(_paxRecord('size', '3'))),
        [..._header('lib/a.dart', '0'), 1, 2, 3, ...List<int>.filled(509, 0)],
      ]),
      'a git archive tar': _tar([
        _entry(
          'pax_global_header',
          'g',
          data: latin1.encode(_paxRecord('comment', gitSha)),
        ),
        _entry('pkg/', '5'),
        _entry('pkg/lib/', '5'),
        _entry('pkg/pubspec.yaml', '0', data: latin1.encode('name: pkg\n')),
        _entry(
          'PaxHeader',
          'x',
          data: latin1.encode(_paxRecord('path', 'pkg/lib/$longName')),
        ),
        _file('pkg/lib/trunc'),
        _entry('pkg/lib/link.dart', '2', linkname: 'main.dart'),
      ]),
      'an ordinary pub package': _gz(
        _tar([
          _entry('lib/', '5'),
          _entry('lib/src/', '5'),
          _entry('pubspec.yaml', '0', data: latin1.encode('name: p\n')),
          _file('lib/p.dart'),
          _entry('././@LongLink', 'L', data: [...latin1.encode(longName), 0]),
          _file('lib/trunc'),
          _file('test/p_test.dart'),
        ]),
      ),
    };
    for (final MapEntry<String, List<int>> e in benign.entries) {
      test('accepts ${e.key}', () async {
        _expectOk(e.value);
        expect(await _verdictChunked(e.value, 7), {'ok': true});
      });
    }

    final Map<String, String> malformed = {
      'a length that is not a number': 'zz path=lib/a.dart\n',
      'an empty length': ' path=lib/a.dart\n',
      'a length past the data': '99 path=lib/a.dart\n',
      'a length too short for its own record': '3 path=lib/a.dart\n',
      'a length ending inside the record': '10 path=lib/a.dart\n',
      'a record with no newline': '20 path=lib/a.dart\nx',
      'a record with no equals sign': '9 nopath\n',
      'trailing bytes after the last record':
          '${_paxRecord('path', 'lib/a.dart')}\n',
      'a path with a NUL byte': _paxRecord('path', 'lib/a\x00../../b'),
      'an empty path': _paxRecord('path', ''),
    };
    for (final MapEntry<String, String> e in malformed.entries) {
      test('fails closed on ${e.key}', () {
        final Map<String, Object?> verdict = _verdict(
          _gz(_pax([_file('lib/a.dart')], e.value)),
        );
        expect(verdict.keys, ['unscannable'], reason: '$verdict');
      });
    }
  });

  group('unreadable archives fail closed', () {
    test('an empty archive', () {
      _expectUnscannable([], 'the archive is empty');
    });
    test('garbage bytes', () {
      _expectUnscannable([1, 2, 3], 'the tar archive is truncated');
    });
    test('a truncated tar', () {
      _expectUnscannable(
        _header('lib/a.dart', '0', size: 100),
        'the tar archive is truncated',
      );
    });
    test('entries with no end marker', () {
      _expectUnscannable(
        [_file('lib/a.dart')].expand((e) => e).toList(),
        'the tar archive is truncated',
      );
    });
    test('a non-numeric size', () {
      final List<int> h = _header('lib/a.dart', '0');
      _put(h, 124, 'zzzzzzzzzzz\x00', 12);
      _expectUnscannable([
        ...h,
        ...List<int>.filled(512, 0),
      ], "an entry's size is not a number");
    });
    test('a negative or overflowing base-256 size fails closed', () {
      final List<int> h = _header('lib/a.dart', '0');
      h[124] = 0xFF;
      _expectUnscannable([
        ...h,
        ...List<int>.filled(512, 0),
      ], "an entry's size is not a number");
    });
    test('an overflowing pax size fails closed', () {
      const records = '29 size=99999999999999999999\n';
      _expectUnscannable(
        _gz(
          _tar([
            _entry('x', 'x', data: latin1.encode(records)),
            _file('lib/a.dart'),
          ]),
        ),
        'a pax size is not a number',
      );
    });
    test('an unknown entry kind', () {
      _expectUnscannable(
        _gz(_tar([_entry('lib/a.dart', 'Z')])),
        "an entry has kind 'Z', which cannot be scanned",
      );
    });
    test('a sparse entry', () {
      _expectUnscannable(
        _gz(_tar([_entry('lib/a.dart', 'S')])),
        'a sparse entry cannot be scanned',
      );
    });
  });

  group('gzip framing variants keep their verdicts', () {
    test('concatenated gzip members scan clean', () {
      _expectOk([
        ..._gz(_tar([_file('lib/a.dart')])),
        ..._gz(_tar([_file('lib/b.dart')])),
      ]);
    });
    test('a hostile entry split across gzip members is refused', () {
      final List<int> tar = _tar([
        _entry('lib/evil.dart', '1', linkname: '../outside.txt'),
      ]);
      final int cut = tar.length ~/ 2;
      _expectRefusal(
        [..._gz(tar.sublist(0, cut)), ..._gz(tar.sublist(cut))],
        'hard-link',
        'lib/evil.dart',
        '../outside.txt',
      );
    });
    test('trailing NUL padding scans clean', () {
      _expectOk([
        ..._gz(_tar([_file('lib/a.dart')])),
        ...List<int>.filled(100, 0),
      ]);
    });
    test('trailing junk fails the inflate', () {
      _expectUnscannable([
        ..._gz(_tar([_file('lib/a.dart')])),
        1,
        2,
        3,
      ], 'the deflate stream cannot be decoded');
    });
  });

  group('the streaming walk matches the in-memory verdicts', () {
    for (final chunkSize in [1, 2, 3, 7, 511, 512, 513, 1024, 65536]) {
      test('chunk size $chunkSize', () async {
        for (final List<int> archive in _battery()) {
          expect(
            await _verdictChunked(archive, chunkSize),
            _verdict(archive),
            reason: 'archive of ${archive.length} bytes at chunk $chunkSize',
          );
        }
      });
    }
  });

  group('repeat determinism across chunk sizes and iterations', () {
    test('200 iterations of full battery at chunk size 7', () async {
      for (var iter = 0; iter < 200; iter++) {
        for (final List<int> archive in _battery()) {
          expect(
            await _verdictChunked(archive, 7),
            _verdict(archive),
            reason: 'iter $iter: archive of ${archive.length} bytes at chunk 7',
          );
        }
      }
    });

    test('repeated passes across multiple chunk sizes', () async {
      for (var pass = 0; pass < 5; pass++) {
        for (final chunkSize in [1, 2, 3, 5, 7, 16, 511, 512, 1024]) {
          for (final List<int> archive in _battery()) {
            expect(
              await _verdictChunked(archive, chunkSize),
              _verdict(archive),
              reason:
                  'pass $pass: archive of ${archive.length} bytes at chunk $chunkSize',
            );
          }
        }
      }
    });
  });

  group('gzip member framing and tail verification', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pub_scan_framing_test');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });

    test('trailing junk at chunk boundaries fails closed', () async {
      final List<int> cleanGz = _gz(_tar([_file('lib/a.dart')]));
      const expected = <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      };
      final List<int> chunkA1 = cleanGz.sublist(0, cleanGz.length - 4);
      final chunkA2 = <int>[...cleanGz.sublist(cleanGz.length - 4), 1, 2, 3];
      expect(
        await scan.scanArchiveChunks(<List<int>>[chunkA1, chunkA2]),
        expected,
      );

      expect(
        await scan.scanArchiveChunks(<List<int>>[
          cleanGz,
          <int>[1, 2, 3],
        ]),
        expected,
      );

      final junkArchive = <int>[...cleanGz, 1, 2, 3];
      expect(await _verdictChunked(junkArchive, 1), expected);
      expect(_verdict(junkArchive), expected);
      expect(await _verdictFile(dir, 'junk.tar.gz', junkArchive), expected);
    });

    test(
      'trailing NUL padding followed by non-zero byte fails closed',
      () async {
        final List<int> cleanGz = _gz(_tar([_file('lib/a.dart')]));
        final badPadding = <int>[...cleanGz, 0, 0, 0, 1];
        const expected = <String, Object?>{
          'unscannable': 'the deflate stream cannot be decoded',
        };
        await _expectMatchesAll(dir, 'bad_pad.tar.gz', badPadding, expected);
      },
    );

    test('trailing incomplete second member bytes fail closed', () async {
      final List<int> cleanGz = _gz(_tar([_file('lib/a.dart')]));
      const badDeflate = <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      };
      const badMember = <String, Object?>{
        'unscannable': 'a gzip member is truncated',
      };
      await _expectMatchesAll(dir, 'tail_31.tar.gz', <int>[
        ...cleanGz,
        31,
      ], badDeflate);
      await _expectMatchesAll(dir, 'tail_31_139.tar.gz', <int>[
        ...cleanGz,
        31,
        139,
      ], badMember);
      await _expectMatchesAll(dir, 'tail_partial_hdr.tar.gz', <int>[
        ...cleanGz,
        31,
        139,
        8,
        0,
        0,
        0,
        0,
        0,
        0,
        3,
      ], badDeflate);
    });

    test('truncated and corrupted 8-byte trailers fail closed', () async {
      final List<int> cleanGz = _gz(_tar([_file('lib/a.dart')]));
      const badDeflate = <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      };
      await _expectMatchesAll(
        dir,
        'trunc_trailer.tar.gz',
        cleanGz.sublist(0, cleanGz.length - 4),
        badDeflate,
      );
      final corruptCrc = <int>[...cleanGz];
      corruptCrc[corruptCrc.length - 8] ^= 1;
      await _expectMatchesAll(dir, 'bad_crc.tar.gz', corruptCrc, badDeflate);
      final corruptIsize = <int>[...cleanGz];
      corruptIsize[corruptIsize.length - 4] ^= 1;
      await _expectMatchesAll(
        dir,
        'bad_isize.tar.gz',
        corruptIsize,
        badDeflate,
      );
    });

    test('valid optional gzip header fields scan clean', () async {
      final List<int> tarGz = _gz(_tar([_file('lib/a.dart')]));
      const okVerdict = <String, Object?>{'ok': true};
      // A correct FHCRC covers the FEXTRA length bytes too, so this member is
      // clean only when XLEN is part of the header checksum.
      final List<int> extra = _gzWithHeader(
        tarGz,
        _gzHeader(extra: [1, 2, 3, 4], hcrc: true),
      );
      await _expectMatchesAll(dir, 'extra_hcrc.tar.gz', extra, okVerdict);
      final List<int> named = _gzWithHeader(
        tarGz,
        _gzHeader(name: 'pkg.tar', comment: 'built', hcrc: true),
      );
      await _expectMatchesAll(dir, 'named_hcrc.tar.gz', named, okVerdict);
      final List<int> all = _gzWithHeader(
        tarGz,
        _gzHeader(extra: const <int>[], name: 'n', comment: 'c', hcrc: true),
      );
      await _expectMatchesAll(dir, 'all_fields.tar.gz', all, okVerdict);
    });

    test('a gzip header split across chunks keeps one verdict', () async {
      final List<int> tarGz = _gz(_tar([_file('lib/a.dart')]));
      final List<int> header = _gzHeader(
        extra: [1, 2, 3, 4],
        name: 'n',
        comment: 'c',
        hcrc: true,
      );
      final List<int> archive = _gzWithHeader(tarGz, header);
      const okVerdict = <String, Object?>{'ok': true};
      expect(
        await scan.scanArchiveChunks(<List<int>>[
          header.sublist(0, 5),
          header.sublist(5),
          archive.sublist(header.length),
        ]),
        okVerdict,
      );
      expect(
        await scan.scanArchiveChunks(<List<int>>[
          archive.sublist(0, header.length),
          archive.sublist(header.length),
        ]),
        okVerdict,
      );
    });

    test('truncated optional gzip header fields fail closed', () async {
      const badHeader = <String, Object?>{
        'unscannable': 'a gzip header is truncated',
      };
      final List<int> extraHeader = _gzHeader(extra: [1, 2, 3, 4]);
      await _expectMatchesAll(
        dir,
        'trunc_extra_xlen.tar.gz',
        extraHeader.sublist(0, 11),
        badHeader,
      );
      await _expectMatchesAll(
        dir,
        'trunc_extra_data.tar.gz',
        extraHeader.sublist(0, 13),
        badHeader,
      );
      final List<int> nameHeader = _gzHeader(name: 'abc');
      await _expectMatchesAll(
        dir,
        'trunc_name.tar.gz',
        nameHeader.sublist(0, 12),
        badHeader,
      );
      final List<int> commentHeader = _gzHeader(comment: 'abc');
      await _expectMatchesAll(
        dir,
        'trunc_comment.tar.gz',
        commentHeader.sublist(0, 12),
        badHeader,
      );
      final List<int> hcrcHeader = _gzHeader(hcrc: true);
      await _expectMatchesAll(
        dir,
        'trunc_hcrc.tar.gz',
        hcrcHeader.sublist(0, hcrcHeader.length - 1),
        badHeader,
      );
    });

    test('a mismatched gzip header CRC fails closed', () async {
      final List<int> tarGz = _gz(_tar([_file('lib/a.dart')]));
      const badHeader = <String, Object?>{
        'unscannable': 'a gzip member has a bad header',
      };
      final List<int> bad = _gzWithHeader(
        tarGz,
        _gzHeader(extra: [9, 8], hcrc: true, corruptHcrc: true),
      );
      await _expectMatchesAll(dir, 'bad_hcrc.tar.gz', bad, badHeader);
    });

    test('deflate block types and trailer ISIZE trailing zeros', () async {
      const okVerdict = <String, Object?>{'ok': true};
      final List<int> storedGz = ZLibEncoder(
        gzip: true,
        level: 0,
      ).convert(_tar([_file('lib/a.dart')]));
      await _expectMatchesAll(dir, 'stored.tar.gz', storedGz, okVerdict);

      const badDeflate = <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      };
      await _expectMatchesAll(dir, 'stored_junk.tar.gz', <int>[
        ...storedGz,
        1,
        2,
        3,
      ], badDeflate);

      final multiGz = <int>[
        ..._gz(_tar([_file('lib/a.dart')])),
        ..._gz(_tar([_file('lib/b.dart')])),
      ];
      await _expectMatchesAll(dir, 'multi.tar.gz', multiGz, okVerdict);

      final List<int> tarZero = _tar([_file('lib/a.dart')]);
      final paddedTarZero = <int>[..._gz(tarZero), ...List<int>.filled(50, 0)];
      await _expectMatchesAll(
        dir,
        'padded_zero.tar.gz',
        paddedTarZero,
        okVerdict,
      );
    });
  });

  group('scanArchiveFile reads real files', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pub_scan_test');
    });
    tearDown(() async {
      await dir.delete(recursive: true);
    });
    test('every battery verdict matches over real files', () async {
      var i = 0;
      for (final List<int> archive in _battery()) {
        expect(
          await _verdictFile(dir, 'a${i++}.tar.gz', archive),
          _verdict(archive),
          reason: 'archive of ${archive.length} bytes',
        );
      }
    });
    test('a missing file cannot be read', () async {
      expect(await scan.scanArchiveFile('${dir.path}/missing.tar.gz'), {
        'unscannable': 'the archive cannot be read',
      });
    });
    test('a refusal after a large entry short-circuits', () async {
      final List<int> archive = _gz(
        _tar([
          _entry('lib/big.dart', '0', data: List<int>.filled(200000, 7)),
          _entry('lib/evil.dart', '1', linkname: 'lib/a.dart'),
        ]),
      );
      expect(await _verdictFile(dir, 'evil.tar.gz', archive), {
        'refusal': {
          'kind': 'hard-link',
          'path': 'lib/evil.dart',
          'target': 'lib/a.dart',
        },
      });
    });
    test('sequential scans keep no state between archives', () async {
      // The batch entrypoint scans archives back to back in one process, so
      // a refusal, a short-circuit, or an inflate-failure fallback in one
      // archive must not change the next archive's verdict.
      final List<int> clean = _gz(_tar([_entry('lib/ok.dart', '0')]));
      final List<int> hostile = _gz(
        _tar([_entry('lib/evil.dart', '1', linkname: 'lib/a.dart')]),
      );
      final cleanFile = File('${dir.path}/clean.tar.gz')
        ..writeAsBytesSync(clean);
      final hostileFile = File('${dir.path}/hostile.tar.gz')
        ..writeAsBytesSync(hostile);
      expect(await scan.scanArchiveFile(cleanFile.path), {'ok': true});
      expect(await scan.scanArchiveFile(hostileFile.path), {
        'refusal': {
          'kind': 'hard-link',
          'path': 'lib/evil.dart',
          'target': 'lib/a.dart',
        },
      });
      expect(await scan.scanArchiveFile(cleanFile.path), {'ok': true});
    });
  });

  group('adversarial deflate fast-path and security bounds', () {
    test('rejects distance exceeding memberBytes inside _readHuffmanFast', () {
      // Emit 5 literal bytes, then a length-3 back-reference at distance 6
      // (> memberBytes == 5), padded with >16 bytes so _readHuffmanFast
      // executes the offending symbol.
      final w = _BitWriter()
        ..writeBits(1, 1) // BFINAL=1
        ..writeBits(1, 2); // BTYPE=1 (fixed Huffman)
      for (var k = 0; k < 5; k++) {
        w.writeFixedLit(0x41 + k);
      }
      w.writeFixedLit(257); // length = 3
      w.writeFixedDist(5); // distance = 6 (> 5)
      for (var k = 0; k < 32; k++) {
        w.writeFixedLit(0x42);
      }
      w.writeFixedLit(256);
      final List<int> gz = _wrapGz(w.finish(), const <int>[]);
      expect(scan.scanArchiveVerdict(gz), const <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      });
      expect(scan.scanArchiveVerdict(gz), _refScanArchiveVerdict(gz));
    });

    test(
      'rejects distance exceeding memberBytes in second gzip member after wrap',
      () {
        // Member 1 emits >40 KiB (wrapping _out so _outPos >= 32768).
        final List<int> member1 = _gz(
          _tar([
            _entry('lib/big.dart', '0', data: List<int>.filled(45000, 0x61)),
          ]),
        );
        // Member 2 resets memberBytes to 0, emits 5 bytes, then references
        // distance 6 (> member2 bytes, though <= _outPos and <= 32768).
        final w = _BitWriter()
          ..writeBits(1, 1)
          ..writeBits(1, 2);
        for (var k = 0; k < 5; k++) {
          w.writeFixedLit(0x41);
        }
        w.writeFixedLit(257); // length = 3
        w.writeFixedDist(5); // distance = 6
        for (var k = 0; k < 32; k++) {
          w.writeFixedLit(0x41);
        }
        w.writeFixedLit(256);
        final badMember2 = <int>[
          ...member1,
          ..._wrapGz(w.finish(), const <int>[]),
        ];
        expect(scan.scanArchiveVerdict(badMember2), const <String, Object?>{
          'unscannable': 'the deflate stream cannot be decoded',
        });
        expect(
          scan.scanArchiveVerdict(badMember2),
          _refScanArchiveVerdict(badMember2),
        );
      },
    );

    test('rejects invalid literal (286/287) and distance (30/31) codes in fast loop', () {
      for (final badLit in const <int>[286, 287]) {
        final w = _BitWriter()
          ..writeBits(1, 1)
          ..writeBits(1, 2);
        for (var k = 0; k < 16; k++) {
          w.writeFixedLit(0x41);
        }
        w.writeFixedLit(badLit);
        for (var k = 0; k < 32; k++) {
          w.writeFixedLit(0x41);
        }
        w.writeFixedLit(256);
        final List<int> gz = _wrapGz(w.finish(), const <int>[]);
        expect(scan.scanArchiveVerdict(gz), const <String, Object?>{
          'unscannable': 'the deflate stream cannot be decoded',
        });
        expect(scan.scanArchiveVerdict(gz), _refScanArchiveVerdict(gz));
      }
      for (final badDist in const <int>[30, 31]) {
        final w = _BitWriter()
          ..writeBits(1, 1)
          ..writeBits(1, 2);
        for (var k = 0; k < 16; k++) {
          w.writeFixedLit(0x41);
        }
        w.writeFixedLit(257); // length = 3
        w.writeFixedDist(badDist);
        for (var k = 0; k < 32; k++) {
          w.writeFixedLit(0x41);
        }
        w.writeFixedLit(256);
        final List<int> gz = _wrapGz(w.finish(), const <int>[]);
        expect(scan.scanArchiveVerdict(gz), const <String, Object?>{
          'unscannable': 'the deflate stream cannot be decoded',
        });
        expect(scan.scanArchiveVerdict(gz), _refScanArchiveVerdict(gz));
      }
    });

    test('handles RLE overlapping copies and max 32 KiB window across wraps', () {
      // Create >150 KiB tar with RLE patterns (dist=1, dist=3) and 32 KiB
      // periodic patterns crossing 8192-byte flushes and 98304-byte _out wraps.
      final rleData = List<int>.filled(110000, 0x5A);
      final period3Data = List<int>.generate(30000, (i) => 0x41 + (i % 3));
      final win32k = List<int>.generate(
        70000,
        (i) => (i & 32767) < 256 ? (i & 0xFF) : 0x30 + ((i * 7) & 0x1F),
      );
      final List<int> cleanTar = _tar([
        _entry('lib/rle.bin', '0', data: rleData),
        _entry('lib/p3.bin', '0', data: period3Data),
        _entry('lib/win32k.bin', '0', data: win32k),
      ]);
      final List<int> cleanGz = _gz(cleanTar);
      expect(scan.scanArchiveVerdict(cleanGz), const <String, Object?>{
        'ok': true,
      });
      expect(scan.scanArchiveVerdict(cleanGz), _refScanArchiveVerdict(cleanGz));

      final badCrc = <int>[...cleanGz];
      badCrc[badCrc.length - 8] ^= 0x80;
      expect(scan.scanArchiveVerdict(badCrc), _refScanArchiveVerdict(badCrc));
      expect(scan.scanArchiveVerdict(badCrc), const <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      });

      final List<int> hostileAfterWrap = _gz(
        _tar([
          _entry('lib/rle.bin', '0', data: rleData),
          _entry('lib/win32k.bin', '0', data: win32k),
          _entry('lib/evil.dart', '1', linkname: '../secret'),
        ]),
      );
      expect(scan.scanArchiveVerdict(hostileAfterWrap), const <String, Object?>{
        'refusal': {
          'kind': 'hard-link',
          'path': 'lib/evil.dart',
          'target': '../secret',
        },
      });
      expect(
        scan.scanArchiveVerdict(hostileAfterWrap),
        _refScanArchiveVerdict(hostileAfterWrap),
      );
    });

    test('handles empty and single-symbol distance trees in dynamic blocks', () {
      // Dynamic block with 0-symbol distance tree (all literals) for a clean
      // 1024-byte zeroed tar (empty tar with zero end-marker).
      final _BitWriter wClean = _buildDynamicAllLiteralHelper(
        emitBackref: false,
      );
      final List<int> gzClean = _wrapGz(
        wClean.finish(),
        List<int>.filled(1024, 0),
      );
      expect(scan.scanArchiveVerdict(gzClean), const <String, Object?>{
        'ok': true,
      });
      expect(scan.scanArchiveVerdict(gzClean), _refScanArchiveVerdict(gzClean));

      // Empty distance tree (maxBits == 0) that emits a length symbol (257)
      // must fail closed.
      final _BitWriter wBad = _buildDynamicAllLiteralHelper(emitBackref: true);
      final List<int> gzBad = _wrapGz(wBad.finish(), const <int>[]);
      expect(scan.scanArchiveVerdict(gzBad), const <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      });
      expect(scan.scanArchiveVerdict(gzBad), _refScanArchiveVerdict(gzBad));

      // Dynamic block with 1-symbol distance tree (count[1] == 1, dist=1 RLE).
      final _BitWriter wSingle = _buildDynamicSingleDistTar();
      final List<int> gzSingle = _wrapGz(
        wSingle.finish(),
        List<int>.filled(1024, 0),
      );
      expect(scan.scanArchiveVerdict(gzSingle), const <String, Object?>{
        'ok': true,
      });
      expect(
        scan.scanArchiveVerdict(gzSingle),
        _refScanArchiveVerdict(gzSingle),
      );
    });

    test('handles stored blocks after unaligned Huffman and across wraps', () async {
      // Block 0: fixed Huffman ending mid-byte; Block 1: stored block > 9 KiB;
      // Block 2: empty stored block (len=0, bFinal=0); Block 3: final stored
      // block holding the tar end marker.
      final List<int> fullHeader = _header('lib/stored.bin', '0', size: 10000);
      final List<int> part0 = fullHeader.sublist(0, 20);
      final List<int> part1 = fullHeader.sublist(20);
      final payload = List<int>.generate(10000, (i) => i & 0xFF);
      final fullTail = <int>[
        ...payload,
        ...List<int>.filled((-payload.length) % 512, 0),
        ...List<int>.filled(1024, 0),
      ];
      final w = _BitWriter()
        ..writeBits(0, 1) // BFINAL=0
        ..writeBits(1, 2); // BTYPE=1
      part0.forEach(w.writeFixedLit);
      w.writeFixedLit(256);
      // Now write stored block (non-final) of part1 + payload.
      final storedBytes = <int>[...part1, ...fullTail.sublist(0, 10000)];
      w.writeStoredBlock(storedBytes, bFinal: false);
      // Empty stored block (non-final).
      w.writeStoredBlock(const <int>[], bFinal: false);
      // Final stored block with remaining bytes.
      w.writeStoredBlock(fullTail.sublist(10000), bFinal: true);

      final fullRaw = <int>[...part0, ...part1, ...fullTail];
      final List<int> gz = _wrapGz(w.finish(), fullRaw);
      expect(scan.scanArchiveVerdict(gz), const <String, Object?>{'ok': true});
      expect(scan.scanArchiveVerdict(gz), _refScanArchiveVerdict(gz));
      expect(await scan.scanArchiveChunked(gz, 7), _refScanArchiveVerdict(gz));

      // Corrupt NLEN in first stored block -> unscannable.
      final corrupted = <int>[...gz];
      // Find stored header bytes (part1+10000 = 492 + 10000 = 10492 = 0x28FC).
      final int lenIdx = gz.indexOf(0xFC);
      expect(lenIdx, greaterThan(10));
      corrupted[lenIdx + 2] ^= 1;
      expect(
        scan.scanArchiveVerdict(corrupted),
        _refScanArchiveVerdict(corrupted),
      );
      expect(scan.scanArchiveVerdict(corrupted), const <String, Object?>{
        'unscannable': 'the deflate stream cannot be decoded',
      });
    });

    test('enforces name record cap and truncation on skipped large files', () {
      final List<int> overCap = _gz(
        _tar([
          <int>[
            ..._header('big_name', 'L', size: 1048577),
            ...List<int>.filled(1049088, 0x61),
          ],
          _file('lib/a.dart'),
        ]),
      );
      expect(scan.scanArchiveVerdict(overCap), const <String, Object?>{
        'unscannable': 'a name record is too long to scan',
      });
      expect(scan.scanArchiveVerdict(overCap), _refScanArchiveVerdict(overCap));

      // Truncated inside a 150 KiB skipped entry payload.
      final List<int> bigEntry = _entry(
        'lib/big.bin',
        '0',
        data: List<int>.filled(150000, 0x42),
      );
      final List<int> truncBig = _gz(
        bigEntry.sublist(0, bigEntry.length - 512),
      );
      expect(scan.scanArchiveVerdict(truncBig), const <String, Object?>{
        'unscannable': 'the tar archive is truncated',
      });
      expect(
        scan.scanArchiveVerdict(truncBig),
        _refScanArchiveVerdict(truncBig),
      );
    });
  });

  group('deterministic differential fuzzing against reference decoder', () {
    test('3000 valid, hostile, and mutated archives match exactly', () async {
      final rng = Random(0x5EED0771);
      var okCount = 0;
      var refusalCount = 0;
      var unscannableCount = 0;
      const chunkSizes = <int>[1, 3, 7, 64, 513, 4096, 65536];

      for (var i = 0; i < 3000; i++) {
        final List<int> archive = i < 1000
            ? _fuzzValidOrHostileArchive(rng, i)
            : _fuzzMutatedArchive(rng, _fuzzValidOrHostileArchive(rng, i));

        final Map<String, Object?> fast = scan.scanArchiveVerdict(archive);
        final Map<String, Object?> slow = _refScanArchiveVerdict(archive);
        expect(fast, slow, reason: 'whole-buffer mismatch at fuzz case $i');

        if (i % 5 == 0) {
          final int cs = chunkSizes[i % chunkSizes.length];
          final Map<String, Object?> chunked = await scan.scanArchiveChunked(
            archive,
            cs,
          );
          expect(chunked, slow, reason: 'chunk($cs) mismatch at fuzz case $i');
        }

        if (fast.containsKey('ok')) {
          okCount++;
        } else if (fast.containsKey('refusal')) {
          refusalCount++;
        } else {
          unscannableCount++;
        }
      }

      expect(okCount, greaterThan(100));
      expect(refusalCount, greaterThan(200));
      expect(unscannableCount, greaterThan(500));
    });
  });
}

class _BitWriter {
  final BytesBuilder _out = BytesBuilder(copy: false);
  int _acc = 0;
  int _bits = 0;

  void writeBits(int value, int count) {
    _acc |= value << _bits;
    _bits += count;
    while (_bits >= 8) {
      _out.addByte(_acc & 0xFF);
      _acc >>= 8;
      _bits -= 8;
    }
  }

  void writeBitsMsb(int value, int count) {
    var rev = 0;
    for (var i = 0; i < count; i++) {
      rev = (rev << 1) | ((value >> i) & 1);
    }
    writeBits(rev, count);
  }

  void writeFixedLit(int sym) {
    if (sym <= 143) {
      writeBitsMsb(0x30 + sym, 8);
    } else if (sym <= 255) {
      writeBitsMsb(0x190 + (sym - 144), 9);
    } else if (sym <= 279) {
      writeBitsMsb(sym - 256, 7);
    } else {
      writeBitsMsb(0xC0 + (sym - 280), 8);
    }
  }

  void writeFixedDist(int sym) {
    writeBitsMsb(sym, 5);
  }

  void writeStoredBlock(List<int> data, {required bool bFinal}) {
    writeBits(bFinal ? 1 : 0, 1);
    writeBits(0, 2);
    if (_bits > 0) {
      _out.addByte(_acc & 0xFF);
      _acc = 0;
      _bits = 0;
    }
    final int len = data.length;
    final int nlen = (~len) & 0xFFFF;
    _out
      ..addByte(len & 0xFF)
      ..addByte((len >> 8) & 0xFF)
      ..addByte(nlen & 0xFF)
      ..addByte((nlen >> 8) & 0xFF)
      ..add(data);
  }

  List<int> finish() {
    if (_bits > 0) {
      _out.addByte(_acc & 0xFF);
      _acc = 0;
      _bits = 0;
    }
    return _out.toBytes();
  }
}

List<int> _wrapGz(List<int> deflateBody, List<int> rawBytes) {
  final int crc = _crc32Of(rawBytes);
  final int isize = rawBytes.length & 0xFFFFFFFF;
  return <int>[
    31,
    139,
    8,
    0,
    0,
    0,
    0,
    0,
    0,
    3,
    ...deflateBody,
    crc & 0xFF,
    (crc >> 8) & 0xFF,
    (crc >> 16) & 0xFF,
    (crc >> 24) & 0xFF,
    isize & 0xFF,
    (isize >> 8) & 0xFF,
    (isize >> 16) & 0xFF,
    (isize >> 24) & 0xFF,
  ];
}

_BitWriter _buildDynamicAllLiteralHelper({required bool emitBackref}) {
  // Emit a 1024-byte NUL tar end marker (and optionally an invalid backref)
  // using a dynamic block with an empty distance tree (HDIST=1, length=[0]).
  // CL codes: sym 18 (len 1 -> 0), sym 0 (len 2 -> 10), sym 1 (len 3 -> 110),
  // sym 2 (len 3 -> 111).
  final w2 = _BitWriter()
    ..writeBits(1, 1)
    ..writeBits(2, 2)
    ..writeBits(1, 5) // HLIT = 258
    ..writeBits(0, 5) // HDIST = 1
    ..writeBits(14, 4); // HCLEN = 18
  for (var i = 0; i < 18; i++) {
    final int len = switch (i) {
      2 => 1, // sym 18
      3 => 2, // sym 0
      15 => 3, // sym 2
      17 => 3, // sym 1
      _ => 0,
    };
    w2.writeBits(len, 3);
  }
  // CL codes (LSB-first via writeBitsMsb):
  // 18: 0 (1 bit), 0: 2 (2 bits = 10), 1: 6 (3 bits = 110), 2: 7 (3 bits = 111).
  w2
    ..writeBitsMsb(7, 3) // lit[0] = 2
    ..writeBitsMsb(0, 1) // CL 18
    ..writeBits(138 - 11, 7) // 138 zeros
    ..writeBitsMsb(0, 1) // CL 18
    ..writeBits(117 - 11, 7) // 117 zeros (total 255)
    ..writeBitsMsb(7, 3) // lit[256] = 2
    ..writeBitsMsb(6, 3) // lit[257] = 1
    ..writeBitsMsb(2, 2); // dist[0] = 0
  // Lit tree codes: sym 257 -> 0 (1 bit), sym 0 -> 10 (2 bits), sym 256 -> 11 (2 bits).
  for (var k = 0; k < 1024; k++) {
    w2.writeBitsMsb(2, 2); // emit byte 0
  }
  if (emitBackref) {
    w2.writeBitsMsb(0, 1); // sym 257 (length 3) -> triggers empty dist tree!
  }
  w2.writeBitsMsb(3, 2); // sym 256 (EOB)
  return w2;
}

_BitWriter _buildDynamicSingleDistTar() {
  // Dynamic block with 1 distance code of length 1 (distSym=0 -> dist=1)
  // and 3 lit codes: sym 285 (len 1 -> 0, length=258), sym 0 (len 2 -> 10),
  // sym 256 (len 2 -> 11).
  // HLIT = 286 (286 - 257 = 29), HDIST = 1 (0), HCLEN = 18 (14).
  // CL codes: sym 18 (len 1 -> 0), sym 0 (len 2 -> 10), sym 1 (len 3 -> 110),
  // sym 2 (len 3 -> 111).
  final w = _BitWriter()
    ..writeBits(1, 1)
    ..writeBits(2, 2)
    ..writeBits(29, 5) // HLIT = 286
    ..writeBits(0, 5) // HDIST = 1
    ..writeBits(14, 4); // HCLEN = 18
  for (var i = 0; i < 18; i++) {
    final int len = switch (i) {
      2 => 1, // sym 18
      3 => 2, // sym 0
      15 => 3, // sym 2
      17 => 3, // sym 1
      _ => 0,
    };
    w.writeBits(len, 3);
  }
  w
    ..writeBitsMsb(7, 3) // lit[0] = 2
    ..writeBitsMsb(0, 1) // CL 18
    ..writeBits(138 - 11, 7) // 138 zeros
    ..writeBitsMsb(0, 1) // CL 18
    ..writeBits(117 - 11, 7) // 117 zeros (total 255)
    ..writeBitsMsb(7, 3) // lit[256] = 2
    ..writeBitsMsb(0, 1) // CL 18
    ..writeBits(28 - 11, 7) // lit[257..284] = 0 (28 zeros)
    ..writeBitsMsb(6, 3) // lit[285] = 1
    ..writeBitsMsb(6, 3); // dist[0] = 1
  // Emit 1 zero literal + 3x length-258 at dist=1 + 249 zero literals = 1024 bytes.
  w.writeBitsMsb(2, 2); // byte 0
  for (var k = 0; k < 3; k++) {
    w
      ..writeBitsMsb(0, 1) // sym 285 -> length 258
      ..writeBits(0, 1); // distSym 0 -> distance 1
  }
  for (var k = 0; k < 249; k++) {
    w.writeBitsMsb(2, 2); // byte 0 (1 + 774 + 249 = 1024)
  }
  w.writeBitsMsb(3, 2); // sym 256 (EOB)
  return w;
}

List<int> _fuzzValidOrHostileArchive(Random rng, int index) {
  final memberCount = rng.nextInt(3) == 0 ? 2 : 1;
  final members = <List<int>>[];
  for (var m = 0; m < memberCount; m++) {
    final int entryCount = 1 + rng.nextInt(5);
    final entries = <List<int>>[];
    for (var e = 0; e < entryCount; e++) {
      final int shape = rng.nextInt(12);
      final String name = switch (shape) {
        0 => '/abs_$e.dart',
        1 => '../climb_$e.dart',
        2 => r'lib\..\..\escape.dart',
        _ => 'lib/pkg_${index}_${m}_$e.dart',
      };
      if (shape == 3) {
        entries.add(
          _entry(name, '1', linkname: rng.nextBool() ? 'lib/a.dart' : '../x'),
        );
      } else if (shape == 4) {
        final String target = switch (rng.nextInt(3)) {
          0 => '/etc/passwd',
          1 => '../../escape',
          _ => 'other.dart',
        };
        entries.add(_entry(name, '2', linkname: target));
      } else if (shape == 5) {
        entries.add(_entry('lib/dir_$e/', '5'));
      } else if (shape == 6) {
        final long = 'lib/${'x' * (80 + rng.nextInt(80))}.dart';
        entries.add(
          _entry('././@LongLink', 'L', data: [...latin1.encode(long), 0]),
        );
        entries.add(_file('lib/short.dart'));
      } else if (shape == 7) {
        final String rec = _paxRecord(
          rng.nextBool() ? 'path' : 'linkpath',
          rng.nextBool() ? '../../pax_evil' : 'lib/pax_ok.dart',
        );
        entries.add(_entry('pax', 'x', data: latin1.encode(rec)));
        entries.add(_entry('lib/a.dart', rng.nextBool() ? '2' : '0'));
      } else if (shape == 8 && e == 0) {
        entries.add(
          _entry(
            'g',
            'g',
            data: latin1.encode(_paxRecord('comment', 'sha123')),
          ),
        );
      } else {
        final int size = switch (rng.nextInt(5)) {
          0 => 0,
          1 => rng.nextInt(600),
          2 => 4096 + rng.nextInt(5000),
          3 => 35000 + rng.nextInt(5000),
          _ => rng.nextInt(64),
        };
        final int fill = 0x30 + rng.nextInt(40);
        final data = rng.nextBool()
            ? List<int>.filled(size, fill)
            : List<int>.generate(size, (k) => (fill + k * 13) & 0xFF);
        entries.add(_entry(name, '0', data: data));
      }
    }
    members.add(_tar(entries));
  }

  // Plain tar sometimes.
  if (memberCount == 1 && rng.nextInt(8) == 0) {
    return members[0];
  }

  final out = <int>[];
  for (final tar in members) {
    final int level = const <int>[0, 1, 6, 9][rng.nextInt(4)];
    final List<int> rawGz = ZLibEncoder(gzip: true, level: level).convert(tar);
    if (rng.nextInt(3) == 0) {
      final List<int> hdr = _gzHeader(
        extra: rng.nextBool() ? [1, 2, rng.nextInt(256)] : null,
        name: rng.nextBool() ? 'p.tar' : null,
        comment: rng.nextBool() ? 'c' : null,
        hcrc: rng.nextBool(),
      );
      out.addAll(_gzWithHeader(rawGz, hdr));
    } else {
      out.addAll(rawGz);
    }
  }
  if (rng.nextInt(5) == 0) {
    out.addAll(List<int>.filled(1 + rng.nextInt(32), 0));
  }
  return out;
}

List<int> _fuzzMutatedArchive(Random rng, List<int> base) {
  if (base.isEmpty) return base;
  final copy = <int>[...base];
  switch (rng.nextInt(6)) {
    case 0:
      // Truncate at random point.
      final int cut = rng.nextInt(copy.length);
      return copy.sublist(0, cut);
    case 1:
      // Flip 1..3 bytes at random offsets.
      final int flips = 1 + rng.nextInt(3);
      for (var k = 0; k < flips; k++) {
        copy[rng.nextInt(copy.length)] ^= 1 + rng.nextInt(255);
      }
      return copy;
    case 2:
      // Flip in the last 16 bytes (trailer/tail).
      final int start = copy.length > 16 ? copy.length - 16 : 0;
      copy[start + rng.nextInt(copy.length - start)] ^= 1 << rng.nextInt(8);
      return copy;
    case 3:
      // Append trailing garbage.
      return <int>[...copy, 1 + rng.nextInt(250), rng.nextInt(256)];
    case 4:
      // Append incomplete second gzip member header.
      const extra = <int>[31, 139, 8, 0, 0];
      return <int>[...copy, ...extra.sublist(0, 1 + rng.nextInt(5))];
    default:
      // Splice out a middle slice.
      if (copy.length > 20) {
        final int a = rng.nextInt(copy.length - 10);
        final int b = a + 1 + rng.nextInt(copy.length - a - 1);
        return <int>[...copy.sublist(0, a), ...copy.sublist(b)];
      }
      return copy;
  }
}

// ---------------------------------------------------------------------------
// Reference slow decoder (exact pre-optimization byte-by-byte / bit-by-bit
// specification) for differential testing against the fast scanner.
// ---------------------------------------------------------------------------

const _refBadDeflate = 'the deflate stream cannot be decoded';
const _refMaxCollectBytes = 1048576;

class _RefUnscannable implements Exception {
  _RefUnscannable(this.detail);
  final String detail;
}

class _RefRefusal {
  _RefRefusal(this.kind, this.path, this.target);
  final String kind;
  final String path;
  final String target;
}

class _RefNeedMore implements Exception {
  const _RefNeedMore();
}

Never _refUnscannable(String detail) => throw _RefUnscannable(detail);

class _RefCursor {
  _RefCursor(this._buf);
  List<int> _buf;
  bool eof = false;
  int _pos = 0;

  bool ready(int n) => _pos + n <= _buf.length;

  void ensure(int n) {
    if (ready(n)) return;
    if (eof) _refUnscannable('the tar archive is truncated');
    throw const _RefNeedMore();
  }

  int byte(int offset) => _buf[_pos + offset];

  List<int> slice(int offset, int n) =>
      _buf.sublist(_pos + offset, _pos + offset + n);

  void advance(int n) => _pos += n;

  void add(List<int> chunk) {
    if (_pos >= 65536) {
      final int drop = _pos < _buf.length ? _pos : _buf.length;
      _buf = _buf.sublist(drop);
      _pos -= drop;
    }
    _buf.addAll(chunk);
  }
}

bool _refIsAbs(String path) =>
    path.startsWith('/') || (path.length >= 2 && path[1] == ':');

bool _refPathEscapes(String name) {
  final String normalized = name.replaceAll(r'\', '/');
  if (_refIsAbs(normalized)) return true;
  var depth = 0;
  for (final String seg in normalized.split('/')) {
    if (seg == '' || seg == '.') continue;
    if (seg == '..') {
      if (depth == 0) return true;
      depth--;
    } else {
      depth++;
    }
  }
  return false;
}

bool _refSymlinkEscapes(String linkPath, String target) {
  if (target == '') return true;
  final String normalized = target.replaceAll(r'\', '/');
  if (_refIsAbs(normalized)) return true;
  var depth = 0;
  final List<String> holding = linkPath.split('/');
  for (var i = 0; i < holding.length - 1; i++) {
    final String seg = holding[i];
    if (seg == '' || seg == '.') continue;
    depth++;
  }
  for (final String seg in normalized.split('/')) {
    if (seg == '' || seg == '.') continue;
    if (seg == '..') {
      if (depth <= 0) return true;
      depth--;
    } else {
      depth++;
    }
  }
  return false;
}

String _refCutNulAt(_RefCursor cursor, int start, int end) {
  var cut = end;
  for (var i = start; i < end; i++) {
    if (cursor.byte(i) == 0) {
      cut = i;
      break;
    }
  }
  return latin1.decode(cursor.slice(start, cut - start), allowInvalid: false);
}

int _refParseNumber(List<int> field, String what) {
  if (field[0] >= 128) {
    if (field[0] == 255) _refUnscannable("an entry's $what is not a number");
    int v = field[0] - 128;
    for (var i = 1; i < field.length; i++) {
      v = v * 256 + field[i];
      if (v < 0 || v > 0x1FFFFFFFFFFFFF) {
        _refUnscannable("an entry's $what is not a number");
      }
    }
    return v;
  }
  final String text = latin1
      .decode(field, allowInvalid: false)
      .split('\x00')
      .first
      .trim();
  if (text == '') return 0;
  var v = 0;
  for (final int unit in text.codeUnits) {
    final int d = unit - 0x30;
    if (d < 0 || d > 7) _refUnscannable("an entry's $what is not a number");
    v = v * 8 + d;
  }
  return v;
}

int _refParsePaxSize(String val) {
  final String text = val.trim();
  if (text.isEmpty) _refUnscannable('a pax size is not a number');
  var v = 0;
  for (final int unit in text.codeUnits) {
    final int d = unit - 0x30;
    v = v * 10 + d;
    if (d < 0 || d > 9 || v < 0 || v > 0x1FFFFFFFFFFFFF) {
      _refUnscannable('a pax size is not a number');
    }
  }
  return v;
}

({String? path, String? linkpath, int? size}) _refParsePaxRecords(String text) {
  String? path;
  String? linkpath;
  int? size;
  var pos = 0;
  while (pos < text.length) {
    final int space = text.indexOf(' ', pos);
    if (space < 0) _refUnscannable('a pax record has no length prefix');
    final String digits = text.substring(pos, space);
    if (digits.isEmpty ||
        digits.length > 8 ||
        !digits.codeUnits.every((int u) => u >= 0x30 && u <= 0x39)) {
      _refUnscannable('a pax record has no length prefix');
    }
    final int length = int.parse(digits);
    if (length < digits.length + 4 || pos + length > text.length) {
      _refUnscannable('a pax record length is out of range');
    }
    final int end = pos + length - 1;
    if (text.codeUnitAt(end) != 0x0a) {
      _refUnscannable('a pax record does not end in a newline');
    }
    final String record = text.substring(space + 1, end);
    pos += length;
    final int eq = record.indexOf('=');
    if (eq < 1) _refUnscannable('a pax record has no key');
    final String key = record.substring(0, eq);
    final String val = record.substring(eq + 1);
    if (key == 'path' || key == 'linkpath') {
      if (val.contains('\x00')) {
        _refUnscannable('a pax $key contains a NUL byte');
      }
      if (key == 'path') {
        if (val.isEmpty) _refUnscannable('a pax path is empty');
        path = val;
      } else {
        linkpath = val;
      }
    } else if (key == 'size') {
      size = _refParsePaxSize(val);
    }
  }
  return (path: path, linkpath: linkpath, size: size);
}

class _RefTarScan {
  final _RefCursor _cursor = _RefCursor(<int>[]);
  bool _finished = false;
  String? _pname;
  String? _plink;
  String? _ppath;
  String? _plinkpath;
  int? _psize;
  String? _gpath;
  String? _glinkpath;

  bool get finished => _finished;

  _RefRefusal? pumpAfter(List<int> chunk) {
    _cursor.add(chunk);
    return pump();
  }

  _RefRefusal? finish() {
    _cursor.eof = true;
    final _RefRefusal? refusal = pump();
    if (refusal != null) return refusal;
    if (!_finished) _refUnscannable('the tar archive is truncated');
    return null;
  }

  void _clearPending() {
    _pname = _plink = _ppath = _plinkpath = null;
  }

  String _resolve(String header, String? pending, String? global) =>
      pending ?? global ?? header;

  _RefRefusal? _classifyLink(String hName, String hLinkname, String kind) {
    final String name = _resolve(hName, _ppath ?? _pname, _gpath);
    final String dest = _resolve(hLinkname, _plinkpath ?? _plink, _glinkpath);
    _clearPending();
    if (_refPathEscapes(name)) return _RefRefusal('path', name, dest);
    if (kind == '1') return _RefRefusal('hard-link', name, dest);
    if (_refSymlinkEscapes(name, dest)) {
      return _RefRefusal('symlink', name, dest);
    }
    return null;
  }

  void _storeNameRecord(String kind, int size) {
    if (!_cursor.ready(512 + size)) {
      if (_cursor.eof) _refUnscannable('the tar archive is truncated');
      if (size > _refMaxCollectBytes) {
        _refUnscannable('a name record is too long to scan');
      }
      throw const _RefNeedMore();
    }
    if (size > _refMaxCollectBytes) {
      _refUnscannable('a name record is too long to scan');
    }
    final String text = size == 0
        ? ''
        : latin1.decode(_cursor.slice(512, size), allowInvalid: false);
    if (kind == 'L') {
      _pname = text.split('\x00').first;
    } else if (kind == 'K') {
      _plink = text.split('\x00').first;
    } else if (kind == 'g') {
      final ({String? linkpath, String? path, int? size}) recs =
          _refParsePaxRecords(text);
      _gpath = recs.path ?? _gpath;
      _glinkpath = recs.linkpath ?? _glinkpath;
    } else {
      final ({String? linkpath, String? path, int? size}) recs =
          _refParsePaxRecords(text);
      _ppath = recs.path;
      _plinkpath = recs.linkpath;
      _psize = recs.size;
    }
  }

  _RefRefusal? _entry() {
    String hName = _refCutNulAt(_cursor, 0, 100);
    final String prefix = _refCutNulAt(_cursor, 345, 500);
    if (prefix != '') hName = '$prefix/$hName';
    if (hName == '') _refUnscannable('an entry has no name');
    final int hSize = _refParseNumber(_cursor.slice(124, 12), 'size');
    final hType = String.fromCharCode(_cursor.byte(156));
    final String hLinkname = _refCutNulAt(_cursor, 157, 257);

    final kind = hType == '\x00' ? '0' : hType;
    final int size = _psize ?? hSize;
    _psize = null;
    final int skip = 512 + size + (-size) % 512;
    if (kind == '1' || kind == '2') {
      final _RefRefusal? refusal = _classifyLink(hName, hLinkname, kind);
      _cursor.advance(skip);
      return refusal;
    }
    final String name = _resolve(hName, _ppath ?? _pname, _gpath);
    if (_refPathEscapes(name)) {
      _cursor.advance(skip);
      return _RefRefusal('path', name, '');
    }
    if ('LKxg'.contains(kind)) {
      _storeNameRecord(kind, size);
    } else if ('05D346'.contains(kind)) {
      _clearPending();
    } else if (kind == 'S') {
      _refUnscannable('a sparse entry cannot be scanned');
    } else {
      _refUnscannable("an entry has kind '$kind', which cannot be scanned");
    }
    _cursor.advance(skip);
    return null;
  }

  _RefRefusal? pump() {
    try {
      for (;;) {
        _cursor.ensure(512);
        var zero = true;
        for (var j = 0; j < 512; j++) {
          if (_cursor.byte(j) != 0) {
            zero = false;
            break;
          }
        }
        if (zero) {
          _finished = true;
          return null;
        }
        final _RefRefusal? refusal = _entry();
        if (refusal != null) return refusal;
      }
    } on _RefNeedMore {
      return null;
    }
  }
}

final Uint32List _refCrcTable = () {
  final t = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var j = 0; j < 8; j++) {
      c = (c >>> 1) ^ ((c & 1) * 0xEDB88320);
    }
    t[i] = c;
  }
  return t;
}();

int _refCrc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _refCrcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
  }
  return ~c;
}

final Uint8List _refCodeOrder = base64Decode('EBESAAgHCQYKBQsEDAMNAg4BDw==');

class _RefHuffmanTree {
  _RefHuffmanTree(this.table, this.maxBits);
  final Uint32List table;
  final int maxBits;

  static _RefHuffmanTree? build(
    List<int> lens,
    int max, {
    bool isDist = false,
  }) {
    var maxBits = 0;
    var totalSymbols = 0;
    final count = Uint16List(max + 1);
    for (final l in lens) {
      if (l > max) return null;
      if (l > 0) {
        count[l]++;
        if (l > maxBits) maxBits = l;
        totalSymbols++;
      }
    }
    if (totalSymbols == 0) {
      return isDist ? _RefHuffmanTree(Uint32List(1), 0) : null;
    }
    if (isDist && totalSymbols == 1 && count[1] == 1) {
      final t = Uint32List(2);
      t[0] = t[1] = (lens.indexOf(1) << 8) | 1;
      return _RefHuffmanTree(t, 1);
    }
    var left = 1;
    for (var len = 1; len <= max; len++) {
      left = (left << 1) - count[len];
      if (left < 0) return null;
    }
    if (left != 0) return null;

    final nextCode = Uint16List(maxBits + 1);
    var code = 0;
    for (var b = 1; b <= maxBits; b++) {
      nextCode[b] = code = (code + count[b - 1]) << 1;
    }

    final table = Uint32List(1 << maxBits);
    for (var sym = 0; sym < lens.length; sym++) {
      final int len = lens[sym];
      if (len == 0) continue;
      final int c = nextCode[len]++;
      var rev = 0;
      for (var i = 0; i < len; i++) {
        rev = (rev << 1) | ((c >> i) & 1);
      }
      final int fill = 1 << (maxBits - len);
      for (var k = 0; k < fill; k++) {
        table[rev | (k << len)] = (sym << 8) | len;
      }
    }
    return _RefHuffmanTree(table, maxBits);
  }

  int decode(int Function(int) peek, void Function(int) consume) {
    if (maxBits == 0) _refUnscannable(_refBadDeflate);
    final int entry = table[peek(maxBits)];
    consume(entry & 0xFF);
    return entry >> 8;
  }
}

final _RefHuffmanTree _refFixedLitTree = () {
  final lengths = List<int>.filled(288, 8);
  lengths.fillRange(144, 256, 9);
  lengths.fillRange(256, 280, 7);
  return _RefHuffmanTree.build(lengths, 9)!;
}();

final _RefHuffmanTree _refFixedDistTree = _RefHuffmanTree.build(
  List<int>.filled(32, 5),
  5,
  isDist: true,
)!;

enum _RefS { sniff, tar, hdr, blk, strd, dyn, huff, trlr, tail, done }

class _RefArchiveScanner {
  List<int> _buf = <int>[];
  int _pos = 0;
  int _bitBuf = 0;
  int _bitCount = 0;
  bool _eof = false;
  bool _tailNul = false;

  _RefS _state = _RefS.sniff;
  _RefTarScan? _walk;
  _RefRefusal? _refusal;

  final _window = Uint8List(32768);
  int _windowPos = 0;
  int _memberBytes = 0;
  int _crc = 0xFFFFFFFF;

  final _outBuf = Uint8List(8192);
  int _outPos = 0;
  int _bFinal = 0;
  int _storedLen = -1;
  _RefHuffmanTree? _litTree;
  _RefHuffmanTree? _distTree;

  final List<int> _dyn = List<int>.filled(4, 0);
  List<int>? _codeLengths;
  List<int>? _dynLengths;
  _RefHuffmanTree? _clTree;

  bool _needBits(int n) {
    while (_bitCount < n) {
      if (_pos >= _buf.length) {
        if (_eof) _refUnscannable(_refBadDeflate);
        return false;
      }
      _bitBuf |= _buf[_pos++] << _bitCount;
      _bitCount += 8;
    }
    return true;
  }

  int _peek(int n) => _bitBuf & ((1 << n) - 1);

  void _consume(int n) {
    _bitBuf >>= n;
    _bitCount -= n;
  }

  int _readBits(int n) {
    final int val = _peek(n);
    _consume(n);
    return val;
  }

  void _align() => _consume(_bitCount % 8);

  bool _needBytes(int n, [String msg = _refBadDeflate]) {
    _align();
    if (_buf.length - _pos >= n - (_bitCount ~/ 8)) return true;
    if (_eof) _refUnscannable(msg);
    return false;
  }

  int _readByte() {
    if (_bitCount >= 8) return _readBits(8);
    _align();
    return _buf[_pos++];
  }

  int _readUint32() =>
      _readByte() |
      (_readByte() << 8) |
      (_readByte() << 16) |
      (_readByte() << 24);

  int _byteAt(int offset) {
    _align();
    return _buf[_pos + offset];
  }

  _RefRefusal? _emitByte(int b) {
    _outBuf[_outPos++] = b;
    _window[_windowPos] = b;
    _windowPos = (_windowPos + 1) & 0x7FFF;
    _memberBytes++;
    _crc = _refCrcTable[(_crc ^ b) & 0xFF] ^ (_crc >>> 8);
    return _outPos == _outBuf.length ? _flushOut() : null;
  }

  _RefRefusal? _flushOut() {
    if (_outPos == 0) return _refusal;
    final int count = _outPos;
    _outPos = 0;
    if (_walk != null && !_walk!.finished) {
      final _RefRefusal? r = _walk!.pumpAfter(_outBuf.sublist(0, count));
      if (r != null) _refusal = r;
    }
    return _refusal;
  }

  bool _sniff() {
    if (!_needBytes(1, 'the archive is empty')) return false;
    _walk ??= _RefTarScan();
    if (_byteAt(0) != 31) {
      _state = _RefS.tar;
    } else if (_buf.length - _pos < 2) {
      if (!_eof) return false;
      _state = _RefS.tar;
    } else {
      _state = _byteAt(1) == 139 ? _RefS.hdr : _RefS.tar;
    }
    return true;
  }

  int _headerTextEnd(int from) {
    final int nul = _buf.indexOf(0, _pos + from);
    if (nul >= 0) return nul - _pos + 1;
    if (_eof) _refUnscannable('a gzip header is truncated');
    return -1;
  }

  bool _parseMemberHeader() {
    if (!_needBytes(10, 'a gzip member is truncated')) return false;
    final int m0 = _byteAt(0);
    final int m1 = _byteAt(1);
    final int cm = _byteAt(2);
    final int flg = _byteAt(3);
    if (m0 != 31 || m1 != 139 || cm != 8 || (flg & 0xE0) != 0) {
      _refUnscannable('a gzip member has a bad header');
    }
    var end = 10;
    if ((flg & 4) != 0) {
      if (!_needBytes(end + 2, 'a gzip header is truncated')) return false;
      end += 2 + (_byteAt(end) | (_byteAt(end + 1) << 8));
      if (!_needBytes(end, 'a gzip header is truncated')) return false;
    }
    for (final bit in const <int>[8, 16]) {
      if ((flg & bit) == 0) continue;
      end = _headerTextEnd(end);
      if (end < 0) return false;
    }
    if ((flg & 2) != 0) {
      if (!_needBytes(end + 2, 'a gzip header is truncated')) return false;
      final int crc16 = _byteAt(end) | (_byteAt(end + 1) << 8);
      if (crc16 != (_refCrc32(_buf.sublist(_pos, _pos + end)) & 0xFFFF)) {
        _refUnscannable('a gzip member has a bad header');
      }
      end += 2;
    }
    _pos += end;
    _memberBytes = 0;
    _windowPos = 0;
    _crc = 0xFFFFFFFF;
    _state = _RefS.blk;
    return true;
  }

  bool _readBlockHeader() {
    if (!_needBits(3)) return false;
    _bFinal = _readBits(1);
    final int bType = _readBits(2);
    if (bType == 1) {
      _litTree = _refFixedLitTree;
      _distTree = _refFixedDistTree;
    }
    _state = switch (bType) {
      0 => _RefS.strd,
      1 => _RefS.huff,
      2 => _RefS.dyn,
      _ => _refUnscannable(_refBadDeflate),
    };
    return true;
  }

  bool _readStored() {
    if (_storedLen < 0) {
      if (!_needBytes(4)) return false;
      final int len = _readByte() | (_readByte() << 8);
      if ((len ^ (_readByte() | (_readByte() << 8))) != 0xFFFF) {
        _refUnscannable(_refBadDeflate);
      }
      _storedLen = len;
    }
    while (_storedLen > 0) {
      if (!_needBytes(1) || _emitByte(_readByte()) != null) return false;
      _storedLen--;
    }
    _storedLen = -1;
    _state = _bFinal == 1 ? _RefS.trlr : _RefS.blk;
    return true;
  }

  void _repeatDyn(int val, int count, int total) {
    if (_dyn[3] + count > total) _refUnscannable(_refBadDeflate);
    _dynLengths!.fillRange(_dyn[3], _dyn[3] + count, val);
    _dyn[3] += count;
  }

  bool _decodeDynamicLengths(int total) {
    while (_dyn[3] < total) {
      if (!_needBits(14)) return false;
      final int sym = _clTree!.decode(_peek, _consume);
      if (sym < 16) {
        _dynLengths![_dyn[3]++] = sym;
      } else if (sym == 16) {
        if (_dyn[3] == 0) _refUnscannable(_refBadDeflate);
        _repeatDyn(_dynLengths![_dyn[3] - 1], 3 + _readBits(2), total);
      } else if (sym <= 18) {
        _repeatDyn(0, sym == 17 ? 3 + _readBits(3) : 11 + _readBits(7), total);
      } else {
        _refUnscannable(_refBadDeflate);
      }
    }
    return true;
  }

  bool _readDynamicHeader() {
    if (_dyn[0] == 0) {
      if (!_needBits(14)) return false;
      _dyn[0] = _readBits(5) + 257;
      _dyn[1] = _readBits(5) + 1;
      _dyn[2] = _readBits(4) + 4;
      _codeLengths = List<int>.filled(19, 0);
    }
    if (_clTree == null) {
      for (int i = _dyn[3]; i < _dyn[2]; i++) {
        if (!_needBits(3)) {
          _dyn[3] = i;
          return false;
        }
        _codeLengths![_refCodeOrder[i]] = _readBits(3);
      }
      _dyn[3] = 0;
      _clTree = _RefHuffmanTree.build(_codeLengths!, 7);
      if (_clTree == null) _refUnscannable(_refBadDeflate);
      _dynLengths = List<int>.filled(_dyn[0] + _dyn[1], 0);
    }
    final int total = _dyn[0] + _dyn[1];
    if (!_decodeDynamicLengths(total)) return false;
    final List<int> dyn = _dynLengths!;
    _litTree = _RefHuffmanTree.build(dyn.sublist(0, _dyn[0]), 15);
    _distTree = _RefHuffmanTree.build(dyn.sublist(_dyn[0]), 15, isDist: true);
    if (_litTree == null || _distTree == null) _refUnscannable(_refBadDeflate);
    _dyn.fillRange(0, 4, 0);
    _codeLengths = _dynLengths = _clTree = null;
    _state = _RefS.huff;
    return true;
  }

  int _decodeLength(int sym) {
    final int i = sym - 257;
    if (i == 28) return 258;
    if (i < 8) return i + 3;
    final int extra = (i - 4) >> 2;
    return (((4 | (i & 3)) << extra) + 3) + _readBits(extra);
  }

  int _decodeDistance(int sym) {
    if (sym < 4) return sym + 1;
    final int extra = (sym - 2) >> 1;
    return (((2 | (sym & 1)) << extra) + 1) + _readBits(extra);
  }

  bool _copyWindow(int length, int distance) {
    if (distance > _memberBytes || distance > 32768) {
      _refUnscannable(_refBadDeflate);
    }
    int srcPos = (_windowPos - distance) & 0x7FFF;
    for (var i = 0; i < length; i++) {
      if (_emitByte(_window[srcPos]) != null) return false;
      srcPos = (srcPos + 1) & 0x7FFF;
    }
    return true;
  }

  bool _readHuffman() {
    while (true) {
      if (!_needBits(48)) return false;
      final int sym = _litTree!.decode(_peek, _consume);
      if (sym < 256) {
        if (_emitByte(sym) != null) return false;
      } else if (sym == 256) {
        _state = _bFinal == 1 ? _RefS.trlr : _RefS.blk;
        return true;
      } else if (sym <= 285) {
        final int length = _decodeLength(sym);
        final int distSym = _distTree!.decode(_peek, _consume);
        if (distSym > 29) _refUnscannable(_refBadDeflate);
        if (!_copyWindow(length, _decodeDistance(distSym))) return false;
      } else {
        _refUnscannable(_refBadDeflate);
      }
    }
  }

  bool _readTrailer() {
    if (_flushOut() != null) return false;
    if (!_needBytes(8)) return false;
    if (_readUint32() != (~_crc & 0xFFFFFFFF) ||
        _readUint32() != (_memberBytes & 0xFFFFFFFF)) {
      _refUnscannable(_refBadDeflate);
    }
    _state = _RefS.tail;
    return true;
  }

  bool _readTail() {
    _align();
    while (_pos < _buf.length) {
      final int b = _byteAt(0);
      if (_tailNul || b == 0) {
        if (_readByte() != 0 && _tailNul) _refUnscannable(_refBadDeflate);
        _tailNul = true;
      } else if (b == 31) {
        if (!_needBytes(2)) return false;
        if (_byteAt(1) != 139) _refUnscannable(_refBadDeflate);
        _state = _RefS.hdr;
        return true;
      } else {
        _refUnscannable(_refBadDeflate);
      }
    }
    if (_eof) _state = _RefS.done;
    return _eof;
  }

  bool _stepTar() {
    if (_pos < _buf.length) {
      final List<int> chunk = _buf.sublist(_pos);
      _pos = _buf.length;
      final _RefRefusal? refusal = _walk!.pumpAfter(chunk);
      if (refusal != null) {
        _refusal = refusal;
        return false;
      }
      if (_walk!.finished) _state = _RefS.done;
    }
    if (_eof) {
      _state = _RefS.done;
      _refusal = _walk!.finish();
    }
    return false;
  }

  _RefRefusal? _pump() {
    while (_state != _RefS.done && _refusal == null) {
      final bool ok = switch (_state) {
        _RefS.sniff => _sniff(),
        _RefS.tar => _stepTar(),
        _RefS.hdr => _parseMemberHeader(),
        _RefS.blk => _readBlockHeader(),
        _RefS.strd => _readStored(),
        _RefS.dyn => _readDynamicHeader(),
        _RefS.huff => _readHuffman(),
        _RefS.trlr => _readTrailer(),
        _RefS.tail => _readTail(),
        _ => false,
      };
      if (!ok) break;
    }
    return _refusal;
  }

  _RefRefusal? add(List<int> chunk) {
    if (_pos >= 65536) {
      _buf = _buf.sublist(_pos);
      _pos = 0;
    }
    _buf.addAll(chunk);
    return _pump();
  }

  _RefRefusal? finish() {
    _eof = true;
    final _RefRefusal? refusal = _pump() ?? _flushOut();
    if (refusal != null) return refusal;
    if (_state == _RefS.tail) _state = _RefS.done;
    if (_state != _RefS.done) _refUnscannable(_refBadDeflate);
    return _walk?.finish();
  }
}

Map<String, Object?> _refScanArchiveVerdict(List<int> bytes) {
  final scanner = _RefArchiveScanner();
  try {
    final _RefRefusal? r = scanner.add(bytes) ?? scanner.finish();
    return r == null
        ? const <String, Object?>{'ok': true}
        : <String, Object?>{
            'refusal': {'kind': r.kind, 'path': r.path, 'target': r.target},
          };
  } on _RefUnscannable catch (e) {
    return <String, Object?>{'unscannable': e.detail};
  }
}
