/// A self-contained SHA-256 over bytes, with no package dependencies.
///
/// The incremental worker hashes file contents for change detection and
/// configuration keys. The digest is compared for equality only; the worker
/// never trusts a digest it did not compute itself.
library;

import 'dart:io';
import 'dart:typed_data';

// Every intermediate value is masked to 32 bits before exceeding integer
// precision.

final Uint32List _k = Uint32List.fromList(const [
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
]);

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
Uint8List sha256(List<int> bytes) {
  final Uint8List data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  return sha256Range(data, 0, data.length);
}

/// The SHA-256 digest of the bytes of [data] from [start] up to [end].
///
/// Whole blocks are read in place: only the last one or two, which carry the
/// padding, are copied.
Uint8List sha256Range(Uint8List data, int start, int end) {
  RangeError.checkValidRange(start, end, data.length);
  final int length = end - start;
  final int whole = start + (length & ~63);
  final state = Uint32List.fromList(_initState);
  final w = Uint32List(64);
  _compress(state, w, data, start, whole);
  return _finalize(state, w, data, whole, end - whole, length);
}

Uint8List _finalize(
  Uint32List state,
  Uint32List w,
  Uint8List data,
  int offset,
  int rest,
  int totalLength,
) {
  final tail = Uint8List(rest < 56 ? 64 : 128);
  tail.setRange(0, rest, data, offset);
  tail[rest] = 0x80;
  ByteData.sublistView(tail).setUint64(tail.length - 8, totalLength * 8);
  _compress(state, w, tail, 0, tail.length);

  final out = Uint8List(32);
  final view = ByteData.sublistView(out);
  for (var i = 0; i < 8; i++) {
    view.setUint32(i * 4, state[i]);
  }
  return out;
}

/// Feeds the 64-byte blocks of [data] from [start] up to [end] into [state],
/// with [w] as the message schedule.
///
/// A rotation of a 32-bit word is a shift of the word written twice side by
/// side, `x | x << 32`, so the three rotations of one step share one mask.
void _compress(
  Uint32List state,
  Uint32List w,
  Uint8List data,
  int start,
  int end,
) {
  final Uint32List k = _k;
  int h0 = state[0];
  int h1 = state[1];
  int h2 = state[2];
  int h3 = state[3];
  int h4 = state[4];
  int h5 = state[5];
  int h6 = state[6];
  int h7 = state[7];
  for (var at = start; at < end; at += 64) {
    for (var i = 0, j = at; i < 16; i++, j += 4) {
      w[i] =
          (data[j] << 24) |
          (data[j + 1] << 16) |
          (data[j + 2] << 8) |
          data[j + 3];
    }
    for (var i = 16; i < 64; i++) {
      final int x = w[i - 15];
      final int y = w[i - 2];
      final int xx = x | (x << 32);
      final int yy = y | (y << 32);
      w[i] =
          w[i - 16] +
          w[i - 7] +
          (((xx >> 7) ^ (xx >> 18) ^ (x >> 3)) & 0xffffffff) +
          (((yy >> 17) ^ (yy >> 19) ^ (y >> 10)) & 0xffffffff);
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var h = h7;
    for (var i = 0; i < 64; i++) {
      final int ee = e | (e << 32);
      final int t1 =
          h +
          (((ee >> 6) ^ (ee >> 11) ^ (ee >> 25)) & 0xffffffff) +
          (g ^ (e & (f ^ g))) +
          k[i] +
          w[i];
      final int aa = a | (a << 32);
      final int t2 =
          (((aa >> 2) ^ (aa >> 13) ^ (aa >> 22)) & 0xffffffff) +
          ((a & b) | (c & (a | b)));
      h = g;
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
    h7 = (h7 + h) & 0xffffffff;
  }
  state[0] = h0;
  state[1] = h1;
  state[2] = h2;
  state[3] = h3;
  state[4] = h4;
  state[5] = h5;
  state[6] = h6;
  state[7] = h7;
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
  final state = Uint32List.fromList(_initState);
  final w = Uint32List(64);
  final buf = Uint8List(64 * 1024 + 63);
  var pending = 0;
  var totalBytes = 0;
  final RandomAccessFile raf = file.openSync();
  try {
    while (true) {
      final int read = raf.readIntoSync(buf, pending);
      if (read == 0) break;
      totalBytes += read;
      final int available = pending + read;
      final int usable = available & ~63;
      if (usable > 0) {
        _compress(state, w, buf, 0, usable);
      }
      pending = available - usable;
      if (pending > 0 && usable > 0) {
        buf.setRange(0, pending, buf, usable);
      }
    }
  } finally {
    raf.closeSync();
  }
  return _formatHex(_finalize(state, w, buf, 0, pending, totalBytes));
}
