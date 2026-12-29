/// What a worker may keep of the files it reads, by the digest that Bazel sent
/// for each.
library;

import 'dart:typed_data';

// The module compiler is built from these files as a package of its own.
// ignore: always_use_package_imports
import 'worker_protocol.dart';

/// The files that the worker may keep something of what it reads in them, for
/// one request, and whether it read the bytes that Bazel looked at: a file may
/// be saved in between (see [isAsSent]).
class NamedFiles {
  /// The digest that the worker keeps what it makes of a file under.
  final Map<Uri, List<int>> digests = {};

  /// The path of each of these files that is an output of an action of these
  /// rules (see [isOutputAsSent]).
  final Map<Uri, String> outputs = {};

  /// When the request arrived.
  DateTime arrival = _never;
  static final DateTime _never = DateTime.fromMillisecondsSinceEpoch(0);

  /// The files whose bytes had another digest, or that were not there.
  final Set<String> late = {};

  /// How many bytes were hashed.
  int hashed = 0;

  /// The [checksumOf] of each file whose first read had its digest. The compile
  /// of a large module reads a source three times, and a checksum costs a small
  /// part of a hash. A later read with another checksum makes the file late.
  final Map<Uri, int> _sums = {};

  /// Takes note of what was read of [file]: [bytes], or null for nothing.
  void check(Uri file, Uint8List? bytes) {
    if (bytes != null) {
      final int sum = checksumOf(bytes);
      if (_sums[file] == sum) return;
      if (!_sums.containsKey(file)) {
        if (_isAsSent(file, bytes)) {
          _sums[file] = sum;
          return;
        }
      }
    }
    late.add('$file');
  }

  bool _isAsSent(Uri file, Uint8List bytes) {
    if (outputs[file] case final String path when isTimely(path, arrival)) {
      return true;
    }
    hashed += bytes.length;
    return hasDigest(bytes, digests[file]!);
  }

  /// Forgets all, for the next request.
  void clear() {
    digests.clear();
    outputs.clear();
    arrival = _never;
    late.clear();
    hashed = 0;
    _sums.clear();
  }
}

/// Whether [bytes] have the [digest] that names their file: the one Bazel sent,
/// or, of 32 bytes, the SHA-256 that this program computed or an index holds.
bool hasDigest(Uint8List bytes, List<int> digest) => switch (digest) {
  Uint8List(length: 64) => isAsSent(digest, bytes),
  Uint8List(length: 32) => _same(digest, sha256Of(bytes)),
  _ => false,
};

bool _same(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return a.length == b.length;
}

/// A multiplicative checksum of [bytes], to tell apart what one file held at
/// two times. It is no cryptographic hash: it guards against chance, not
/// against somebody who looks for two texts with one checksum. What names a
/// file is its SHA-256.
int checksumOf(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final int words = bytes.length & ~7;
  var sum = 0;
  for (var i = 0; i < words; i += 8) {
    sum = (sum ^ data.getUint64(i, Endian.host)) * _factor;
    sum ^= sum >>> 32;
  }
  for (var i = words; i < bytes.length; i++) {
    sum = (sum ^ bytes[i]) * _factor;
    sum ^= sum >>> 32;
  }
  // The length last: added first, a change of the first byte could make up for
  // it, and zeros at the end would go unseen.
  sum = (sum ^ bytes.length) * _factor;
  return sum ^ sum >>> 32;
}

/// Any large odd number will do.
const int _factor = 0x1e3779b9 << 32 | 0x7f4a7c15;
