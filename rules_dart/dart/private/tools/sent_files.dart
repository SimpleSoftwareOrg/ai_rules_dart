/// What a lint or summary request may keep of the sources it reads.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:rules_dart_worker/named_files.dart';

/// The sources that one request reads, and whether each had the digest Bazel
/// sent for it.
///
/// Bazel looks at a file before a worker reads it, and a file may be saved in
/// between. The request is answered with what was read, as a new worker would
/// answer it. But a session or a recorded summary is found again by the digests
/// that Bazel sent: kept of another text, it would answer for the old text once
/// the file is put back. So nothing is kept when [asSent] is false.
final class SentFiles {
  SentFiles(this._digests);

  /// The digest of each input, by its normalized absolute path.
  final Map<String, Uint8List> _digests;
  final NamedFiles _named = NamedFiles();

  /// The input that each path names, or null for what the worker wrote itself.
  final Map<String, Uri?> _inputs = {};

  /// Whether every source had its digest. With no digest, or with one of
  /// another function than SHA-256 or BLAKE3, that cannot be told, and it is
  /// false.
  bool get asSent => _named.late.isEmpty;

  /// How many bytes were hashed.
  int get hashed => _named.hashed;

  /// Takes note of what was read at [path], an input or a staged link to one:
  /// [bytes], or null when nothing was there.
  void saw(String path, Uint8List? bytes) {
    final Uri? input = _inputs.putIfAbsent(path, () => _input(path));
    if (input != null) _named.check(input, bytes);
  }

  /// Reads the file at [path] and takes note of it.
  Uint8List read(String path) {
    final Uint8List bytes;
    try {
      bytes = File(path).readAsBytesSync();
    } on FileSystemException {
      saw(path, null);
      rethrow;
    }
    saw(path, bytes);
    return bytes;
  }

  Uri? _input(String path) {
    String input = p.normalize(p.absolute(path));
    if (!_digests.containsKey(input)) {
      if (!FileSystemEntity.isLinkSync(input)) return null;
      input = p.normalize(p.absolute(Link(input).targetSync()));
    }
    final uri = Uri.file(input);
    _named.digests[uri] = _digests[input] ?? const [];
    return uri;
  }
}
