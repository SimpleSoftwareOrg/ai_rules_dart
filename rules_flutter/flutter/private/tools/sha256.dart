/// A self-contained SHA-256 over bytes, with no package dependencies.
///
/// The incremental worker hashes file contents for change detection and
/// configuration keys. The digest is compared for equality only; the worker
/// never trusts a digest it did not compute itself.
library;

import 'dart:io';

// ignore: avoid_js_rounded_ints — every intermediate value is masked to 32
// bits before it can exceed the integer precision.

const _k = [
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5,
  0xd807aa98,
  0x12835b01,
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174,
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da,
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967,
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85,
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070,
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3,
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa,
  0xa4506ceb,
  0xbef9a3f7,
  0xc67178f2,
];

int _rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;

List<int> _pad(List<int> bytes) {
  final int bitLength = bytes.length * 8;
  final padded = [...bytes, 0x80];
  while (padded.length % 64 != 56) {
    padded.add(0);
  }
  for (var i = 7; i >= 0; i--) {
    padded.add((bitLength >> (i * 8)) & 0xff);
  }
  return padded;
}

List<int> _compress(
  List<int> bytes,
  int length,
  int offset,
  List<int> h,
  List<int> w,
) {
  int h0 = h[0];
  int h1 = h[1];
  int h2 = h[2];
  int h3 = h[3];
  int h4 = h[4];
  int h5 = h[5];
  int h6 = h[6];
  int h7 = h[7];
  for (var off = offset; off < length; off += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] =
          (bytes[off + i * 4] << 24) |
          (bytes[off + i * 4 + 1] << 16) |
          (bytes[off + i * 4 + 2] << 8) |
          bytes[off + i * 4 + 3];
    }
    for (var i = 16; i < 64; i++) {
      final int s0 =
          _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final int s1 =
          _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var hVal = h7;
    for (var i = 0; i < 64; i++) {
      final int s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final int ch = (e & f) ^ ((~e) & g);
      final int t1 = (hVal + s1 + ch + _k[i] + w[i]) & 0xffffffff;
      final int s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final int maj = (a & b) ^ (a & c) ^ (b & c);
      final int t2 = (s0 + maj) & 0xffffffff;
      hVal = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + hVal) & 0xffffffff;
  }
  return [h0, h1, h2, h3, h4, h5, h6, h7];
}

List<int> _digestToBytes(List<int> h) {
  final out = <int>[];
  for (final v in h) {
    out.addAll([(v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff]);
  }
  return out;
}

const _initState = <int>[
  0x6a09e667,
  0xbb67ae85,
  0x3c6ef372,
  0xa54ff53a,
  0x510e527f,
  0x9b05688c,
  0x1f83d9ab,
  0x5be0cd19,
];

/// The SHA-256 digest of [bytes] as 32 bytes.
List<int> sha256(List<int> bytes) {
  final List<int> padded = _pad(bytes);
  final w = List<int>.filled(64, 0);
  return _digestToBytes(_compress(padded, padded.length, 0, _initState, w));
}

const _hex = '0123456789abcdef';

String _formatHex(List<int> digest) {
  final out = StringBuffer();
  for (final b in digest) {
    out.write(_hex[(b >> 4) & 0xf]);
    out.write(_hex[b & 0xf]);
  }
  return out.toString();
}

/// The SHA-256 digest of [bytes] as 64 lowercase hex characters.
String sha256Hex(List<int> bytes) => _formatHex(sha256(bytes));

/// The SHA-256 digest of [file] streamed in fixed-size blocks as 64 hex chars.
String sha256FileHex(File file) {
  var h = List<int>.of(_initState);
  final w = List<int>.filled(64, 0);
  final buf = List<int>.filled(64 * 1024, 0);
  final tail = <int>[];
  var totalBytes = 0;
  final RandomAccessFile raf = file.openSync();
  try {
    while (true) {
      final int read = raf.readIntoSync(buf);
      if (read == 0) break;
      totalBytes += read;
      tail.addAll(buf.sublist(0, read));
      final int usable = tail.length & ~63;
      if (usable > 0) {
        h = _compress(tail, usable, 0, h, w);
        tail.removeRange(0, usable);
      }
    }
  } finally {
    raf.closeSync();
  }
  final padded = <int>[...tail, 0x80];
  while ((padded.length % 64) != 56) {
    padded.add(0);
  }
  final int bitLength = totalBytes * 8;
  for (var i = 7; i >= 0; i--) {
    padded.add((bitLength >> (i * 8)) & 0xff);
  }
  h = _compress(padded, padded.length, 0, h, w);
  return _formatHex(_digestToBytes(h));
}
