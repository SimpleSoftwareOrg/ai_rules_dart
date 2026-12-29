// Which files a worker read as Bazel saw them, and which it read too late to
// keep anything of.

import 'dart:convert';
import 'dart:typed_data';

import 'package:rules_dart_worker/named_files.dart';
import 'package:rules_dart_worker/worker_protocol.dart';
import 'package:test/test.dart';

Uint8List _hexOf(Uint8List bytes) => utf8.encode(
  [
    for (final int byte in sha256Of(bytes))
      byte.toRadixString(16).padLeft(2, '0'),
  ].join(),
);

void main() {
  final Uri file = Uri.parse('file:///a.dart');
  final Uint8List text = utf8.encode('int a() => 1;\n');
  final Uint8List other = utf8.encode('int a() => 2;\n');

  NamedFiles named(List<int> digest) => NamedFiles()..digests[file] = digest;

  test('a file read with its digest is hashed once and not late', () {
    for (final Uint8List digest in [_hexOf(text), sha256Of(text)]) {
      final NamedFiles files = named(digest)
        ..check(file, text)
        ..check(file, Uint8List.fromList(text));
      expect(files.late, isEmpty);
      expect(files.hashed, text.length);
    }
  });

  test('a file read with other bytes is late, at any read', () {
    for (final reads in <List<Uint8List?>>[
      [other],
      [null],
      [text, other],
      [text, null],
      [other, text],
      [text, text, other],
    ]) {
      final NamedFiles files = named(_hexOf(text));
      for (final bytes in reads) {
        files.check(file, bytes);
      }
      expect(files.late, {'$file'}, reason: '$reads');
    }
  });

  test('a digest of another function names nothing', () {
    for (final List<int> digest in [
      <int>[],
      [1],
      Uint8List(32),
      Uint8List(64),
      utf8.encode('0' * 40),
      utf8.encode('0' * 64),
      utf8.encode('0' * 96),
    ]) {
      expect(hasDigest(text, digest), isFalse, reason: '$digest');
    }
  });

  test('a request starts with nothing of the one before', () {
    final NamedFiles files = named(_hexOf(text))
      ..check(file, text)
      ..check(file, other)
      ..clear();
    expect(files.late, isEmpty);
    expect(files.hashed, 0);
    files
      ..digests[file] = _hexOf(other)
      ..check(file, other);
    expect(files.late, isEmpty);
    expect(files.hashed, other.length);
  });

  test('the checksum tells zeros at the end, whatever the first byte', () {
    for (var length = 1; length < 40; length++) {
      final sums = <int>{};
      for (var more = 0; more < 16; more++) {
        for (var first = 0; first < 256; first++) {
          sums.add(checksumOf(Uint8List(length + more)..[0] = first));
        }
      }
      expect(sums, hasLength(16 * 256));
    }
  });

  test('the checksum tells one changed byte at each place', () {
    for (var length = 0; length < 40; length++) {
      final bytes = Uint8List(length);
      final sums = <int>{checksumOf(bytes), checksumOf(Uint8List(length + 1))};
      for (var i = 0; i < length; i++) {
        bytes[i] = 1;
        sums.add(checksumOf(bytes));
        bytes[i] = 0;
      }
      expect(sums, hasLength(length + 2));
    }
  });
}
