/// SHA digest helpers for the Apple bundling tools.
///
/// Pure-Dart SHA-1 (RFC 3174) and the SHA-256 wrapper over `sha256.dart`,
/// used for `_CodeSignature/CodeResources` hashing and bundle file digests.

import 'dart:typed_data';

import 'sha256.dart' as sha256lib;

// ---------------------------------------------------------------------------
// Pure-Dart SHA-1 (RFC 3174); SHA-256 lives in sha256.dart.
// ---------------------------------------------------------------------------

/// Computes the 20-byte SHA-1 digest of [data] per RFC 3174.
///
/// Whole blocks are read in place: only the last one or two, which carry the
/// padding, are copied.
Uint8List sha1Bytes(List<int> data) {
  final Uint8List bytes = data is Uint8List ? data : Uint8List.fromList(data);
  final int length = bytes.length;
  final int whole = length & ~63;
  final state = Uint32List.fromList(const [
    0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0, //
  ]);
  final w = Uint32List(80);
  _sha1Compress(state, w, bytes, whole);

  final int rest = length - whole;
  final tail = Uint8List(rest < 56 ? 64 : 128);
  tail.setRange(0, rest, bytes, whole);
  tail[rest] = 0x80;
  ByteData.sublistView(tail).setUint64(tail.length - 8, length * 8);
  _sha1Compress(state, w, tail, tail.length);

  final out = Uint8List(20);
  final view = ByteData.sublistView(out);
  for (var i = 0; i < 5; i++) {
    view.setUint32(i * 4, state[i]);
  }
  return out;
}

/// Feeds the 64-byte blocks of [data] up to [end] into [state], with [w] as
/// the message schedule. The 80 steps run as four loops, one per function and
/// constant.
void _sha1Compress(Uint32List state, Uint32List w, Uint8List data, int end) {
  int h0 = state[0], h1 = state[1], h2 = state[2], h3 = state[3];
  int h4 = state[4];
  for (var at = 0; at < end; at += 64) {
    for (var i = 0, j = at; i < 16; i++, j += 4) {
      w[i] =
          (data[j] << 24) |
          (data[j + 1] << 16) |
          (data[j + 2] << 8) |
          data[j + 3];
    }
    for (var i = 16; i < 80; i++) {
      final int x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
      w[i] = (x << 1) | (x >> 31);
    }
    int a = h0, b = h1, c = h2, d = h3, e = h4;
    for (var i = 0; i < 20; i++) {
      final int t =
          ((a << 5) | (a >> 27)) + (d ^ (b & (c ^ d))) + e + 0x5A827999 + w[i];
      e = d;
      d = c;
      c = ((b << 30) | (b >> 2)) & 0xFFFFFFFF;
      b = a;
      a = t & 0xFFFFFFFF;
    }
    for (var i = 20; i < 40; i++) {
      final int t =
          ((a << 5) | (a >> 27)) + (b ^ c ^ d) + e + 0x6ED9EBA1 + w[i];
      e = d;
      d = c;
      c = ((b << 30) | (b >> 2)) & 0xFFFFFFFF;
      b = a;
      a = t & 0xFFFFFFFF;
    }
    for (var i = 40; i < 60; i++) {
      final int t =
          ((a << 5) | (a >> 27)) +
          ((b & c) | (d & (b | c))) +
          e +
          0x8F1BBCDC +
          w[i];
      e = d;
      d = c;
      c = ((b << 30) | (b >> 2)) & 0xFFFFFFFF;
      b = a;
      a = t & 0xFFFFFFFF;
    }
    for (var i = 60; i < 80; i++) {
      final int t =
          ((a << 5) | (a >> 27)) + (b ^ c ^ d) + e + 0xCA62C1D6 + w[i];
      e = d;
      d = c;
      c = ((b << 30) | (b >> 2)) & 0xFFFFFFFF;
      b = a;
      a = t & 0xFFFFFFFF;
    }
    h0 = (h0 + a) & 0xFFFFFFFF;
    h1 = (h1 + b) & 0xFFFFFFFF;
    h2 = (h2 + c) & 0xFFFFFFFF;
    h3 = (h3 + d) & 0xFFFFFFFF;
    h4 = (h4 + e) & 0xFFFFFFFF;
  }
  state[0] = h0;
  state[1] = h1;
  state[2] = h2;
  state[3] = h3;
  state[4] = h4;
}

/// Computes the 32-byte SHA-256 digest of [data] per FIPS 180-4.
Uint8List sha256Bytes(List<int> data) => sha256lib.sha256(data);
