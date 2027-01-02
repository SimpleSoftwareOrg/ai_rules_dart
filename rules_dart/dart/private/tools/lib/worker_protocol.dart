// Shared persistent-worker protocol and path plumbing for the build-action
// runners under `dart/private/tools`.
//
// `analyzer_summary`, `format_runner`, and `kernel_link` each ran Bazel's
// `--persistent_worker` binary protobuf protocol over stdin/stdout with their
// own copy of the framing, request/response codec, and `@param_file`
// expansion; `web_compile_runner` shared the expansion too. This library
// holds the single copy. The module compiler takes it as a source of its own
// build (it is built per SDK by `dart_toolchain`, from no `dart_library`),
// `kernel_link` compiles it through `srcs`, `web_compile_runner` depends on
// the `worker_protocol` target below, and `analyzer_summary` and
// `format_runner` depend on it alongside the `worker_tool_fs` target.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// Expands `@param_file` arguments (multiline format, one argument per line).
///
/// When [skipEmptyLines] is set, blank lines in the file are dropped;
/// otherwise every line becomes an argument. When [keepMissingArg] is set, a
/// `@path` naming a file that does not exist is kept as-is (and a bare `@`
/// is never treated as a reference); otherwise the file is read
/// unconditionally, so a missing file throws a [FileSystemException].
List<String> expandParamFiles(
  List<String> args, {
  bool skipEmptyLines = false,
  bool keepMissingArg = false,
}) {
  final expanded = <String>[];
  for (final arg in args) {
    if (arg.startsWith('@') && (!keepMissingArg || arg.length > 1)) {
      final file = File(arg.substring(1));
      if (keepMissingArg && !file.existsSync()) {
        expanded.add(arg);
        continue;
      }
      for (final String line in file.readAsLinesSync()) {
        if (!skipEmptyLines || line.isNotEmpty) {
          expanded.add(line);
        }
      }
      continue;
    }
    expanded.add(arg);
  }
  return expanded;
}

/// Whether [path] is already a normalized relative path: nonempty, without a
/// Windows drive letter, a backslash, an empty segment, or a `.`/`..`
/// segment.
bool _isNormalizedRelative(String path) {
  final int len = path.length;
  if (len == 0) return false;
  if (_isWindowsDrivePath(path)) return false;
  var segStart = 0;
  for (var i = 0; i <= len; i++) {
    final int c = i < len ? path.codeUnitAt(i) : 0x2f;
    if (c == 0x5c) return false;
    if (c == 0x2f) {
      final int segLen = i - segStart;
      if (segLen == 0) return false;
      if (segLen == 1 && path.codeUnitAt(segStart) == 0x2e) return false;
      if (segLen == 2 &&
          path.codeUnitAt(segStart) == 0x2e &&
          path.codeUnitAt(segStart + 1) == 0x2e) {
        return false;
      }
      segStart = i + 1;
    }
  }
  return true;
}

bool _isAsciiAlpha(int c) =>
    (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a);

bool _isWindowsDrivePath(String s) =>
    s.length >= 2 &&
    _isAsciiAlpha(s.codeUnitAt(0)) &&
    s.codeUnitAt(1) == 0x3a &&
    (s.length == 2 || s.codeUnitAt(2) == 0x2f || s.codeUnitAt(2) == 0x5c);

/// Normalizes [path] to `/`-separated form, resolving `.`/`..` segments and
/// keeping a Windows drive prefix (`C:/...`) when present.
String normalizePath(String path) {
  if (_isNormalizedRelative(path)) return path;
  if (path.isEmpty) return '.';
  final String slashPath = path.contains(r'\')
      ? path.replaceAll(r'\', '/')
      : path;
  String? drivePrefix;
  var rest = slashPath;
  if (_isWindowsDrivePath(slashPath)) {
    drivePrefix = '${slashPath.substring(0, 2)}/';
    rest = slashPath.substring(2);
  }
  final bool isAbs = drivePrefix != null || rest.startsWith('/');
  final List<String> parts = rest.split('/');
  final stack = <String>[];
  for (final part in parts) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (stack.isNotEmpty && stack.last != '..') {
        stack.removeLast();
      } else if (!isAbs) {
        stack.add('..');
      }
    } else {
      stack.add(part);
    }
  }
  if (stack.isEmpty) return drivePrefix ?? (isAbs ? '/' : '.');
  final String joined = stack.join('/');
  if (drivePrefix != null) return '$drivePrefix$joined';
  return isAbs ? '/$joined' : joined;
}

/// The SHA-256 digest of `message`, as 32 bytes.
Uint8List sha256Of(Uint8List message) {
  final state = Uint32List.fromList(const [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, //
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]);
  // The whole blocks of the message, then its rest with the padding.
  final int whole = message.length & ~63;
  final int rest = message.length - whole;
  _sha256Blocks(state, message, whole);
  final tail = Uint8List(rest + 9 > 64 ? 128 : 64)
    ..setRange(0, rest, message, whole);
  tail[rest] = 0x80;
  final int bits = message.length * 8;
  ByteData.sublistView(tail)
    ..setUint32(tail.length - 8, bits ~/ 0x100000000)
    ..setUint32(tail.length - 4, bits & 0xffffffff);
  _sha256Blocks(state, tail, tail.length);
  final out = Uint8List(32);
  final view = ByteData.sublistView(out);
  for (var i = 0; i < 8; i++) {
    view.setUint32(i * 4, state[i]);
  }
  return out;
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
    sum = (sum ^ data.getUint64(i, Endian.host)) * _checksumFactor;
    sum ^= sum >>> 32;
  }
  for (var i = words; i < bytes.length; i++) {
    sum = (sum ^ bytes[i]) * _checksumFactor;
    sum ^= sum >>> 32;
  }
  // The length last: added first, a change of the first byte could make up for
  // it, and zeros at the end would go unseen.
  sum = (sum ^ bytes.length) * _checksumFactor;
  return sum ^ sum >>> 32;
}

/// Any large odd number will do.
const int _checksumFactor = 0x1e3779b9 << 32 | 0x7f4a7c15;

/// Adds the first [length] bytes of [bytes], a multiple of 64, to [state].
///
/// Sixteen rounds are written out on local variables, which the compiler holds
/// in registers: the letters of the specification change places from round to
/// round in place of their values, and `w0` to `w15` are the last 16 words of
/// the message schedule.
void _sha256Blocks(Uint32List state, Uint8List bytes, int length) {
  final Uint32List k = _sha256K;
  final data = ByteData.sublistView(bytes);
  int a = state[0], b = state[1], c = state[2], d = state[3];
  int e = state[4], f = state[5], g = state[6], hh = state[7];
  for (var block = 0; block < length; block += 64) {
    int w0 = data.getUint32(block);
    int w1 = data.getUint32(block + 4);
    int w2 = data.getUint32(block + 8);
    int w3 = data.getUint32(block + 12);
    int w4 = data.getUint32(block + 16);
    int w5 = data.getUint32(block + 20);
    int w6 = data.getUint32(block + 24);
    int w7 = data.getUint32(block + 28);
    int w8 = data.getUint32(block + 32);
    int w9 = data.getUint32(block + 36);
    int w10 = data.getUint32(block + 40);
    int w11 = data.getUint32(block + 44);
    int w12 = data.getUint32(block + 48);
    int w13 = data.getUint32(block + 52);
    int w14 = data.getUint32(block + 56);
    int w15 = data.getUint32(block + 60);
    // `a ^ b` and `b ^ c`, which is the first of the round before.
    int ab;
    int bc = b ^ c;
    for (var i = 0; ; i += 16) {
      hh += _sum1(e) + (g ^ e & (f ^ g)) + k[i] + w0;
      d = (d + hh) & _word;
      ab = a ^ b;
      hh = (hh + _sum0(a) + (b ^ ab & bc)) & _word;
      g += _sum1(d) + (f ^ d & (e ^ f)) + k[i + 1] + w1;
      c = (c + g) & _word;
      bc = hh ^ a;
      g = (g + _sum0(hh) + (a ^ bc & ab)) & _word;
      f += _sum1(c) + (e ^ c & (d ^ e)) + k[i + 2] + w2;
      b = (b + f) & _word;
      ab = g ^ hh;
      f = (f + _sum0(g) + (hh ^ ab & bc)) & _word;
      e += _sum1(b) + (d ^ b & (c ^ d)) + k[i + 3] + w3;
      a = (a + e) & _word;
      bc = f ^ g;
      e = (e + _sum0(f) + (g ^ bc & ab)) & _word;
      d += _sum1(a) + (c ^ a & (b ^ c)) + k[i + 4] + w4;
      hh = (hh + d) & _word;
      ab = e ^ f;
      d = (d + _sum0(e) + (f ^ ab & bc)) & _word;
      c += _sum1(hh) + (b ^ hh & (a ^ b)) + k[i + 5] + w5;
      g = (g + c) & _word;
      bc = d ^ e;
      c = (c + _sum0(d) + (e ^ bc & ab)) & _word;
      b += _sum1(g) + (a ^ g & (hh ^ a)) + k[i + 6] + w6;
      f = (f + b) & _word;
      ab = c ^ d;
      b = (b + _sum0(c) + (d ^ ab & bc)) & _word;
      a += _sum1(f) + (hh ^ f & (g ^ hh)) + k[i + 7] + w7;
      e = (e + a) & _word;
      bc = b ^ c;
      a = (a + _sum0(b) + (c ^ bc & ab)) & _word;
      hh += _sum1(e) + (g ^ e & (f ^ g)) + k[i + 8] + w8;
      d = (d + hh) & _word;
      ab = a ^ b;
      hh = (hh + _sum0(a) + (b ^ ab & bc)) & _word;
      g += _sum1(d) + (f ^ d & (e ^ f)) + k[i + 9] + w9;
      c = (c + g) & _word;
      bc = hh ^ a;
      g = (g + _sum0(hh) + (a ^ bc & ab)) & _word;
      f += _sum1(c) + (e ^ c & (d ^ e)) + k[i + 10] + w10;
      b = (b + f) & _word;
      ab = g ^ hh;
      f = (f + _sum0(g) + (hh ^ ab & bc)) & _word;
      e += _sum1(b) + (d ^ b & (c ^ d)) + k[i + 11] + w11;
      a = (a + e) & _word;
      bc = f ^ g;
      e = (e + _sum0(f) + (g ^ bc & ab)) & _word;
      d += _sum1(a) + (c ^ a & (b ^ c)) + k[i + 12] + w12;
      hh = (hh + d) & _word;
      ab = e ^ f;
      d = (d + _sum0(e) + (f ^ ab & bc)) & _word;
      c += _sum1(hh) + (b ^ hh & (a ^ b)) + k[i + 13] + w13;
      g = (g + c) & _word;
      bc = d ^ e;
      c = (c + _sum0(d) + (e ^ bc & ab)) & _word;
      b += _sum1(g) + (a ^ g & (hh ^ a)) + k[i + 14] + w14;
      f = (f + b) & _word;
      ab = c ^ d;
      b = (b + _sum0(c) + (d ^ ab & bc)) & _word;
      a += _sum1(f) + (hh ^ f & (g ^ hh)) + k[i + 15] + w15;
      e = (e + a) & _word;
      bc = b ^ c;
      a = (a + _sum0(b) + (c ^ bc & ab)) & _word;
      if (i == 48) break;
      w0 = (w0 + w9 + _next0(w1) + _next1(w14)) & _word;
      w1 = (w1 + w10 + _next0(w2) + _next1(w15)) & _word;
      w2 = (w2 + w11 + _next0(w3) + _next1(w0)) & _word;
      w3 = (w3 + w12 + _next0(w4) + _next1(w1)) & _word;
      w4 = (w4 + w13 + _next0(w5) + _next1(w2)) & _word;
      w5 = (w5 + w14 + _next0(w6) + _next1(w3)) & _word;
      w6 = (w6 + w15 + _next0(w7) + _next1(w4)) & _word;
      w7 = (w7 + w0 + _next0(w8) + _next1(w5)) & _word;
      w8 = (w8 + w1 + _next0(w9) + _next1(w6)) & _word;
      w9 = (w9 + w2 + _next0(w10) + _next1(w7)) & _word;
      w10 = (w10 + w3 + _next0(w11) + _next1(w8)) & _word;
      w11 = (w11 + w4 + _next0(w12) + _next1(w9)) & _word;
      w12 = (w12 + w5 + _next0(w13) + _next1(w10)) & _word;
      w13 = (w13 + w6 + _next0(w14) + _next1(w11)) & _word;
      w14 = (w14 + w7 + _next0(w15) + _next1(w12)) & _word;
      w15 = (w15 + w8 + _next0(w0) + _next1(w13)) & _word;
    }
    state[0] = a = (a + state[0]) & _word;
    state[1] = b = (b + state[1]) & _word;
    state[2] = c = (c + state[2]) & _word;
    state[3] = d = (d + state[3]) & _word;
    state[4] = e = (e + state[4]) & _word;
    state[5] = f = (f + state[5]) & _word;
    state[6] = g = (g + state[6]) & _word;
    state[7] = hh = (hh + state[7]) & _word;
  }
}

const _word = 0xffffffff;

// The four sums of rotations. A rotation of a 32-bit word is a shift of the
// word written twice in 64 bits, so those of a sum share one doubling. Bits
// above the 32nd do not reach the ones below in a sum; they go with [_word].

@pragma('vm:prefer-inline')
int _sum0(int x) {
  final int twice = x | x << 32;
  return twice >>> 2 ^ twice >>> 13 ^ twice >>> 22;
}

@pragma('vm:prefer-inline')
int _sum1(int x) {
  final int twice = x | x << 32;
  return twice >>> 6 ^ twice >>> 11 ^ twice >>> 25;
}

@pragma('vm:prefer-inline')
int _next0(int x) {
  final int twice = x | x << 32;
  return twice >>> 7 ^ twice >>> 18 ^ x >>> 3;
}

@pragma('vm:prefer-inline')
int _next1(int x) {
  final int twice = x | x << 32;
  return twice >>> 17 ^ twice >>> 19 ^ x >>> 10;
}

final _sha256K = Uint32List.fromList(const [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, //
  0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
  0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]);

/// The BLAKE3 digest of [message], as 32 bytes: the plain hash of the
/// specification (https://github.com/BLAKE3-team/BLAKE3-specs), without a key.
Uint8List blake3Of(Uint8List message) {
  final words = Uint32List(16);
  // The chaining values of the full subtrees so far, the largest first: one of
  // 2^n chunks for each bit n of the number of chunks before.
  final stack = <Uint32List>[];
  var at = 0;
  for (var chunk = 0; ; chunk++) {
    final bool last = message.length - at <= _blake3Chunk;
    final int end = last ? message.length : at + _blake3Chunk;
    var value = Uint32List.fromList(_blake3Start);
    int flags = _blake3ChunkStart;
    while (end - at > 64) {
      _blake3Words(words, message, at);
      _blake3Compress(value, words, chunk, 64, flags);
      flags = 0;
      at += 64;
    }
    final int length = end - at;
    if (length == 64) {
      _blake3Words(words, message, at);
    } else {
      _blake3Words(words, Uint8List(64)..setRange(0, length, message, at), 0);
    }
    at = end;
    flags |= _blake3ChunkEnd;
    if (last && stack.isEmpty) flags |= _blake3Root;
    _blake3Compress(value, words, chunk, length, flags);
    // Two subtrees of one size are a larger one; at the end all of them are.
    for (int n = chunk + 1; last ? stack.isNotEmpty : n.isEven; n >>= 1) {
      words
        ..setRange(0, 8, stack.removeLast())
        ..setRange(8, 16, value);
      value = Uint32List.fromList(_blake3Start);
      final bool root = last && stack.isEmpty;
      _blake3Compress(
        value,
        words,
        0,
        64,
        root ? _blake3Parent | _blake3Root : _blake3Parent,
      );
    }
    if (last) {
      final digest = Uint8List(32);
      final view = ByteData.sublistView(digest);
      for (var i = 0; i < 8; i++) {
        view.setUint32(4 * i, value[i], Endian.little);
      }
      return digest;
    }
    stack.add(value);
  }
}

const _blake3Chunk = 1024;
const _blake3ChunkStart = 1;
const _blake3ChunkEnd = 2;
const _blake3Parent = 4;
const _blake3Root = 8;

/// The chaining value that a chunk or parent starts from: SHA-256's.
const _blake3Start = [
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, //
  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
];

/// Reads the 64 bytes of [bytes] from [at] into [words].
void _blake3Words(Uint32List words, Uint8List bytes, int at) {
  for (var i = 0, b = at; i < 16; i++, b += 4) {
    words[i] =
        bytes[b] | bytes[b + 1] << 8 | bytes[b + 2] << 16 | bytes[b + 3] << 24;
  }
}

/// Compresses the block [m] of [length] bytes into the chaining value [h].
///
/// Only the lower 32 bits of a variable count: what a sum carries or [_turn]
/// leaves above them goes when a word is turned or stored.
void _blake3Compress(
  Uint32List h,
  Uint32List m,
  int counter,
  int length,
  int flags,
) {
  int m0 = m[0];
  int m1 = m[1];
  int m2 = m[2];
  int m3 = m[3];
  int m4 = m[4];
  int m5 = m[5];
  int m6 = m[6];
  int m7 = m[7];
  int m8 = m[8];
  int m9 = m[9];
  int m10 = m[10];
  int m11 = m[11];
  int m12 = m[12];
  int m13 = m[13];
  int m14 = m[14];
  int m15 = m[15];
  int v0 = h[0];
  int v1 = h[1];
  int v2 = h[2];
  int v3 = h[3];
  int v4 = h[4];
  int v5 = h[5];
  int v6 = h[6];
  int v7 = h[7];
  int v8 = _blake3Start[0];
  int v9 = _blake3Start[1];
  int v10 = _blake3Start[2];
  int v11 = _blake3Start[3];
  var v12 = counter;
  int v13 = counter >>> 32;
  var v14 = length;
  var v15 = flags;
  for (var round = 0; ; round++) {
    v0 += v4 + m0;
    v12 = _turn(v12 ^ v0, 16);
    v8 += v12;
    v4 = _turn(v4 ^ v8, 12);
    v0 += v4 + m1;
    v12 = _turn(v12 ^ v0, 8);
    v8 += v12;
    v4 = _turn(v4 ^ v8, 7);
    v1 += v5 + m2;
    v13 = _turn(v13 ^ v1, 16);
    v9 += v13;
    v5 = _turn(v5 ^ v9, 12);
    v1 += v5 + m3;
    v13 = _turn(v13 ^ v1, 8);
    v9 += v13;
    v5 = _turn(v5 ^ v9, 7);
    v2 += v6 + m4;
    v14 = _turn(v14 ^ v2, 16);
    v10 += v14;
    v6 = _turn(v6 ^ v10, 12);
    v2 += v6 + m5;
    v14 = _turn(v14 ^ v2, 8);
    v10 += v14;
    v6 = _turn(v6 ^ v10, 7);
    v3 += v7 + m6;
    v15 = _turn(v15 ^ v3, 16);
    v11 += v15;
    v7 = _turn(v7 ^ v11, 12);
    v3 += v7 + m7;
    v15 = _turn(v15 ^ v3, 8);
    v11 += v15;
    v7 = _turn(v7 ^ v11, 7);
    v0 += v5 + m8;
    v15 = _turn(v15 ^ v0, 16);
    v10 += v15;
    v5 = _turn(v5 ^ v10, 12);
    v0 += v5 + m9;
    v15 = _turn(v15 ^ v0, 8);
    v10 += v15;
    v5 = _turn(v5 ^ v10, 7);
    v1 += v6 + m10;
    v12 = _turn(v12 ^ v1, 16);
    v11 += v12;
    v6 = _turn(v6 ^ v11, 12);
    v1 += v6 + m11;
    v12 = _turn(v12 ^ v1, 8);
    v11 += v12;
    v6 = _turn(v6 ^ v11, 7);
    v2 += v7 + m12;
    v13 = _turn(v13 ^ v2, 16);
    v8 += v13;
    v7 = _turn(v7 ^ v8, 12);
    v2 += v7 + m13;
    v13 = _turn(v13 ^ v2, 8);
    v8 += v13;
    v7 = _turn(v7 ^ v8, 7);
    v3 += v4 + m14;
    v14 = _turn(v14 ^ v3, 16);
    v9 += v14;
    v4 = _turn(v4 ^ v9, 12);
    v3 += v4 + m15;
    v14 = _turn(v14 ^ v3, 8);
    v9 += v14;
    v4 = _turn(v4 ^ v9, 7);
    if (round == 6) break;
    // The words change places for the next round.
    final first0 = m0;
    m0 = m2;
    m2 = m3;
    m3 = m10;
    m10 = m12;
    m12 = m9;
    m9 = m11;
    m11 = m5;
    m5 = first0;
    final first1 = m1;
    m1 = m6;
    m6 = m4;
    m4 = m7;
    m7 = m13;
    m13 = m14;
    m14 = m15;
    m15 = m8;
    m8 = first1;
  }
  h[0] = v0 ^ v8;
  h[1] = v1 ^ v9;
  h[2] = v2 ^ v10;
  h[3] = v3 ^ v11;
  h[4] = v4 ^ v12;
  h[5] = v5 ^ v13;
  h[6] = v6 ^ v14;
  h[7] = v7 ^ v15;
}

/// The lower 32 bits of [x], turned right by [n], with more bits above them.
@pragma('vm:prefer-inline')
int _turn(int x, int n) {
  final int word = x & 0xffffffff;
  return (word | word << 32) >>> n;
}

/// The 32 bytes of a digest as Bazel sends it (64 hexadecimal digits), or null
/// for anything else: no digest, an empty one, or one of another length.
Uint8List? sentDigest(Uint8List? sent) {
  if (sent == null || sent.length != 64) return null;
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    final int high = _hexDigit(sent[2 * i]);
    final int low = _hexDigit(sent[2 * i + 1]);
    if (high < 0 || low < 0) return null;
    out[i] = high << 4 | low;
  }
  return out;
}

int _hexDigit(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  if (c >= 0x61 && c <= 0x66) return c - 0x57;
  return -1;
}

/// Whether [bytes], read from an input, are what Bazel named by the digest it
/// [sent]: 64 hexadecimal digits of SHA-256 or BLAKE3, as text.
///
/// Bazel looks at a file before a worker reads it, and a file may be saved in
/// between. A worker answers with what it read, but keeps nothing that holds
/// those bytes under a digest that is not theirs: once the file is put back,
/// the digest is right again and what was kept is not. No digest, or one of
/// another function, says nothing of the bytes: that is false too.
///
/// A request does not name Bazel's `--digest_function`, and both functions give
/// 32 bytes. So this tries both, first the one that matched last: it is the same
/// for all files of a server, and only a file that was saved is hashed twice.
bool isAsSent(Uint8List? sent, Uint8List bytes) {
  final Uint8List? digest = sentDigest(sent);
  if (digest == null) return false;
  if (_isSameDigest(
    digest,
    _sentIsBlake3 ? blake3Of(bytes) : sha256Of(bytes),
  )) {
    return true;
  }
  if (_isSameDigest(
    digest,
    _sentIsBlake3 ? sha256Of(bytes) : blake3Of(bytes),
  )) {
    _sentIsBlake3 = !_sentIsBlake3;
    return true;
  }
  return false;
}

/// Whether the last digest that matched was BLAKE3's. It is only the order in
/// which [isAsSent] tries them.
bool _sentIsBlake3 = false;

bool _isSameDigest(Uint8List a, Uint8List b) {
  for (var i = 0; i < 32; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Whether [bytes], just read from the outline, index or kernel at [path], are
/// what Bazel named by the digest it [sent] with a request that had arrived by
/// [arrival].
///
/// To hash such a file would cost more than most of what is done with it, and
/// nobody edits it. But a worker may go on with a request that Bazel gave up (a
/// stopped build with `--worker_sandboxing`, the slower branch of dynamic
/// execution) while the next build writes the file again. So below `bazel-out` the time of the last change decides: Bazel
/// sends a request once its inputs are written, and a file written later has a
/// later time. It is taken after the read, as a change between the two would
/// else go unseen; a change after the read only costs a hash.
///
/// Not covered: what is written in the few milliseconds before the program
/// starts, a clock that is set back, an output tree on a network drive with a
/// clock of its own, a link that leads to another old file than before, a whole
/// folder of old files that is moved there, and on Windows, where only the time
/// of the last write counts, a file that is moved there with an old one.
///
/// Not for sources: one below `bazel-out` may be a link to a file that somebody
/// edits, after Bazel looked at it and before the request.
bool isOutputAsSent(
  String path,
  Uint8List? sent,
  Uint8List bytes,
  DateTime arrival,
) => isTimely(path, arrival) || isAsSent(sent, bytes);

/// Before every file: with this arrival none is [isTimely].
final DateTime _longAgo = DateTime.fromMillisecondsSinceEpoch(0);

/// Whether the file at [path] is below `bazel-out` and was last changed clearly
/// before [arrival] (see [isOutputAsSent]).
///
/// A file may look older than it is: the clock that dates files moves in steps
/// of up to 16 ms (Windows; Linux up to 10), and some file systems keep whole
/// seconds only, or every other one. So 20 ms are left between the two, and a
/// time without a fraction does not count.
///
/// A copy, a move or an unpacked archive can bring an old time of change along,
/// but not an old time of status change. Windows has none: see [WorkerSandbox].
bool isTimely(String path, DateTime arrival) {
  if (!path.startsWith('bazel-out/')) return false;
  final FileStat stat = FileStat.statSync(path);
  if (stat.type != FileSystemEntityType.file) return false;
  final DateTime before = arrival.subtract(const Duration(milliseconds: 20));
  bool isEarlier(DateTime time) =>
      time.isBefore(before) && time.millisecondsSinceEpoch % 1000 != 0;
  return isEarlier(stat.modified) &&
      (Platform.isWindows || isEarlier(stat.changed));
}

// ---------------------------------------------------------------------------
// Bazel worker protocol (`blaze.worker.WorkRequest` / `WorkResponse`)
// ---------------------------------------------------------------------------

/// One Bazel persistent-worker request: the command-line arguments, the
/// input digests Bazel sent, the request id to answer, and whether Bazel
/// cancelled the request (cancelled requests get no response).
final class WorkerRequest {
  const WorkerRequest({
    required this.arguments,
    required this.inputs,
    required this.requestId,
    required this.cancel,
  });

  /// Decodes a raw `WorkRequest` protobuf payload. When [copyDigests] is set
  /// (the default), each input digest is copied out of [bytes] so the decoded
  /// request does not pin the request buffer; otherwise digests view it.
  factory WorkerRequest.read(Uint8List bytes, {bool copyDigests = true}) {
    final arguments = <String>[];
    final inputs = <String, Uint8List>{};
    var requestId = 0;
    var cancel = false;
    final r = WorkerReader(bytes);
    while (!r.isDone) {
      final int tag = r.varint();
      switch (tag >> 3) {
        case 1:
          arguments.add(r.string());
        case 2:
          final WorkerReader nested = r.submessage();
          var path = '';
          var digest = Uint8List(0);
          while (!nested.isDone) {
            final int inputTag = nested.varint();
            switch (inputTag >> 3) {
              case 1:
                path = nested.string();
              case 2:
                final Uint8List raw = nested.bytes();
                digest = copyDigests ? Uint8List.fromList(raw) : raw;
              default:
                nested.skip(inputTag & 7);
            }
          }
          if (path.isNotEmpty) {
            inputs[path] = digest;
          }
        case 3:
          requestId = r.varint();
        case 4:
          cancel = r.varint() != 0;
        default:
          r.skip(tag & 7);
      }
    }
    return WorkerRequest(
      arguments: arguments,
      inputs: inputs,
      requestId: requestId,
      cancel: cancel,
    );
  }

  final List<String> arguments;
  final Map<String, Uint8List> inputs;
  final int requestId;
  final bool cancel;
}

/// One Bazel persistent-worker response: the exit code, the combined output,
/// and the id of the request it answers. [wasCancelled] answers a request
/// Bazel cancelled (`WorkResponse.was_cancelled`, field 4).
final class WorkerResponse {
  const WorkerResponse({
    required this.exitCode,
    required this.output,
    required this.requestId,
    this.wasCancelled = false,
  });

  final int exitCode;
  final String output;
  final int requestId;

  /// Whether this answers a request Bazel cancelled.
  final bool wasCancelled;

  /// Encodes the response as a length-prefixed `WorkResponse` protobuf frame.
  Uint8List write() {
    final body = WorkerWriter();
    if (exitCode != 0) {
      body
        ..varint((1 << 3) | 0)
        ..varint(exitCode);
    }
    if (output.isNotEmpty) {
      final Uint8List utf8Bytes = utf8.encode(output);
      body
        ..varint((2 << 3) | 2)
        ..varint(utf8Bytes.length)
        ..raw(utf8Bytes);
    }
    if (requestId != 0) {
      body
        ..varint((3 << 3) | 0)
        ..varint(requestId);
    }
    if (wasCancelled) {
      body
        ..varint((4 << 3) | 0)
        ..varint(1);
    }
    final Uint8List payload = body.takeBytes();
    final frame = WorkerWriter()
      ..varint(payload.length)
      ..raw(payload);
    return frame.takeBytes();
  }
}

/// The length-prefixed protobuf frames arriving on the worker's stdin as a
/// byte stream: each emitted item is one complete frame.
final class WorkerFrames extends Stream<Uint8List> {
  WorkerFrames(this._source);

  final Stream<List<int>> _source;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final controller = StreamController<Uint8List>();
    final frames = _FrameBuffer();
    late final StreamSubscription<List<int>> sub;
    sub = _source.listen(
      (chunk) {
        frames.add(chunk);
        while (true) {
          final Uint8List? frame = frames.nextFrame();
          if (frame == null) return;
          controller.add(frame);
        }
      },
      onError: controller.addError,
      onDone: controller.close,
      cancelOnError: cancelOnError,
    );
    controller
      ..onPause = sub.pause
      ..onResume = sub.resume
      ..onCancel = sub.cancel;
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

/// Chunk queue reassembling varint-length-prefixed frames in linear time
/// without copying unread bytes on each incoming chunk.
final class _FrameBuffer {
  final _chunks = Queue<Uint8List>();
  int _headOffset = 0;
  int _buffered = 0;

  void add(List<int> chunk) {
    if (chunk.isEmpty) return;
    final Uint8List bytes = chunk is Uint8List
        ? chunk
        : Uint8List.fromList(chunk);
    _chunks.addLast(bytes);
    _buffered += bytes.length;
  }

  Uint8List? nextFrame() {
    final ({int headerLen, int payloadLen})? header = _peekHeader();
    if (header == null) return null;
    if (_buffered < header.headerLen + header.payloadLen) return null;
    _skip(header.headerLen);
    return _take(header.payloadLen);
  }

  ({int headerLen, int payloadLen})? _peekHeader() {
    var len = 0;
    var shift = 0;
    var seen = 0;
    int offset = _headOffset;
    for (final Uint8List chunk in _chunks) {
      for (var i = offset; i < chunk.length; i++) {
        final int b = chunk[i];
        seen++;
        len |= (b & 0x7f) << shift;
        if ((b & 0x80) == 0) return (headerLen: seen, payloadLen: len);
        shift += 7;
      }
      offset = 0;
    }
    return null;
  }

  void _skip(int count) {
    var rem = count;
    _buffered -= count;
    while (rem > 0) {
      final Uint8List head = _chunks.first;
      final int avail = head.length - _headOffset;
      if (rem < avail) {
        _headOffset += rem;
        return;
      }
      rem -= avail;
      _chunks.removeFirst();
      _headOffset = 0;
    }
  }

  Uint8List _take(int length) {
    if (length == 0) return Uint8List(0);
    final out = Uint8List(length);
    var written = 0;
    _buffered -= length;
    while (written < length) {
      final Uint8List head = _chunks.first;
      final int avail = head.length - _headOffset;
      final int need = length - written;
      final n = avail < need ? avail : need;
      out.setRange(written, written + n, head, _headOffset);
      written += n;
      if (n == avail) {
        _chunks.removeFirst();
        _headOffset = 0;
      } else {
        _headOffset += n;
      }
    }
    return out;
  }
}

/// A protobuf reader over a byte buffer.
final class WorkerReader {
  WorkerReader(this._buf);

  final Uint8List _buf;
  int _pos = 0;

  bool get isDone => _pos >= _buf.length;

  int varint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_pos >= _buf.length) {
        throw FormatException(
          'truncated varint at byte $_pos of ${_buf.length}',
        );
      }
      final int b = _buf[_pos++];
      result |= (b & 0x7f) << shift;
      if ((b & 0x80) == 0) return result;
      shift += 7;
    }
  }

  Uint8List bytes() {
    final int len = varint();
    _checkAvailable(len);
    final slice = Uint8List.sublistView(_buf, _pos, _pos + len);
    _pos += len;
    return slice;
  }

  String string() => utf8.decode(bytes());

  WorkerReader submessage() => WorkerReader(bytes());

  void skip(int wireType) {
    switch (wireType) {
      case 0:
        varint();
      case 1:
        _checkAvailable(8);
        _pos += 8;
      case 2:
        final int length = varint();
        _checkAvailable(length);
        _pos += length;
      case 5:
        _checkAvailable(4);
        _pos += 4;
      default:
        throw FormatException('unsupported wire type: $wireType');
    }
  }

  void _checkAvailable(int count) {
    if (count < 0 || count > _buf.length - _pos) {
      throw FormatException(
        'field of $count bytes runs past the end at byte $_pos of '
        '${_buf.length}',
      );
    }
  }
}

/// A protobuf writer accumulating a byte buffer.
final class WorkerWriter {
  final _buf = BytesBuilder(copy: false);

  void varint(int value) {
    var v = value;
    while (v < 0 || v >= 0x80) {
      _buf.addByte((v & 0x7f) | 0x80);
      v = v >>> 7;
    }
    _buf.addByte(v);
  }

  void raw(List<int> bytes) => _buf.add(bytes);

  Uint8List takeBytes() => _buf.takeBytes();
}

/// What a handler answers for one request.
typedef WorkResult = ({int exitCode, String output});

/// Runs the request in [frame], a raw `WorkRequest` payload. [cancelled]
/// completes if Bazel cancels the request while it is running. Bazel sent it at
/// [arrival] or later (see [isOutputAsSent]).
typedef WorkHandler = Future<WorkResult> Function(
  Uint8List frame,
  Future<void> cancelled,
  DateTime arrival,
);

/// When the requests of a worker arrived, at the earliest.
///
/// A request waits unseen while the program is busy: until it reads its input
/// for the first time, and while it works on others. One that is seen then, or
/// right after, may have come at any time since that began. Work that follows
/// other work without a pause is one with it: the input may not have been read
/// in between.
final class Arrivals {
  /// The program is busy from when it [started] until the first request is seen.
  Arrivals(DateTime started) : _busyFrom = started;

  static const _pause = Duration(milliseconds: 20);

  DateTime _busyFrom;
  DateTime? _busyUntil;
  int _running = 0;

  bool _isBusy(DateTime now) =>
      _running > 0 || now.difference(_busyUntil ??= now) < _pause;

  /// The arrival of a request that is seen [now].
  DateTime seen(DateTime now) => _isBusy(now) ? _busyFrom : now;

  /// Notes that some work begins [now].
  void begin(DateTime now) {
    if (!_isBusy(now)) _busyFrom = now;
    _running++;
  }

  /// Notes that work that had begun ends [now].
  void end(DateTime now) {
    _running--;
    _busyUntil = now;
  }
}

/// The sandbox a worker runs in, which tells when a request was sent at the
/// earliest.
///
/// When a build is interrupted, Bazel gives its requests up. It ends the workers
/// that run them, but not those in a sandbox: there the request runs on, while
/// the next build writes its inputs anew, and the worker is used again. If the
/// program is held up, by a debugger or a busy machine, it sees such a request
/// at any time after it was sent. A process that several multiplexed workers
/// share may run on too, but Bazel ends it before it sends another request.
///
/// But Bazel makes the sandbox, starts the program and sends the first request
/// in this order, and each other request after the answer to the one before.
/// That holds for a worker with one request at a time, as all are in a sandbox
/// unless they declare `supports-multiplex-sandboxing`.
final class WorkerSandbox {
  WorkerSandbox._(this._sentAfter);

  /// The sandbox that [folder] is. Outside of one a worker runs in
  /// `<output base>/execroot/<name>`; any other folder is taken for a sandbox.
  factory WorkerSandbox.at(Directory folder) {
    final String above = folder.parent.path;
    if (above.split(Platform.pathSeparator).last == 'execroot') {
      return WorkerSandbox._(null);
    }
    // A late file can look old on Windows (see [isTimely]): compare each.
    if (Platform.isWindows) return WorkerSandbox._(_longAgo);
    return WorkerSandbox._(folder.statSync().modified);
  }

  /// A sandbox with a fixed [sentAfter] timestamp, for tests.
  factory WorkerSandbox.atTime(DateTime sentAfter) =>
      WorkerSandbox._(sentAfter);

  /// The sandbox this program was started in, if any.
  factory WorkerSandbox.current() => WorkerSandbox.at(Directory.current);

  DateTime? _sentAfter;

  /// A time before the current request was sent; null outside of a sandbox.
  DateTime? get sentAfter => _sentAfter;

  /// Notes that an answer will be written after [now]. A time from after it was
  /// written could be later than the next request.
  void answering(DateTime now) {
    if (_sentAfter != null && !Platform.isWindows) _sentAfter = now;
  }
}

/// Wall-clock time, to compare with the times of files. It is never written to
/// an output.
// ignore: no_wall_clock_in_actions
DateTime wallNow() => DateTime.now();

/// The start option with which a test sets a worker's clock ahead.
const workerClockOffsetFlag = '--worker-clock-offset-ms-for-test=';

/// Removes every [workerClockOffsetFlag] from [args] and returns the last
/// offset in milliseconds, or [Duration.zero].
///
/// Only the test driver in `//dart/private/late_read` passes this flag; no
/// Starlark rule passes it.
Duration takeWorkerClockOffset(List<String> args) {
  Duration offset = Duration.zero;
  args.removeWhere((String arg) {
    if (!arg.startsWith(workerClockOffsetFlag)) return false;
    final String raw = arg.substring(workerClockOffsetFlag.length);
    final int? milliseconds = int.tryParse(raw);
    if (milliseconds == null || milliseconds < 0) {
      throw FormatException(
        '$arg: $workerClockOffsetFlag takes a non-negative integer.',
      );
    }
    offset = Duration(milliseconds: milliseconds);
    return true;
  });
  return offset;
}

/// Returns a clock shifted by [offset] from [clock].
DateTime Function() workerClock(
  Duration offset, [
  DateTime Function() clock = wallNow,
]) => offset == Duration.zero ? clock : () => clock().add(offset);

/// The `request_id` and `cancel` fields of a raw `WorkRequest` payload, read
/// without decoding the other fields (a request with thousands of inputs is
/// not decoded twice). `error` is the decode failure, if any; the other fields
/// keep what was read until then.
typedef _Header = ({int requestId, bool cancel, FormatException? error});

_Header _peekHeader(Uint8List frame) {
  final reader = WorkerReader(frame);
  var requestId = 0;
  var cancel = false;
  try {
    while (!reader.isDone) {
      final int tag = reader.varint();
      switch (tag >> 3) {
        case 3:
          requestId = reader.varint();
        case 4:
          cancel = reader.varint() != 0;
        default:
          reader.skip(tag & 7);
      }
    }
  } on FormatException catch (error) {
    return (requestId: requestId, cancel: cancel, error: error);
  }
  return (requestId: requestId, cancel: cancel, error: null);
}

/// The answer to a frame that is not a `WorkRequest`; the text also goes to
/// stderr.
WorkerResponse _malformedResponse(Uint8List frame, _Header header) {
  final report =
      'worker: malformed WorkRequest frame of ${frame.length} bytes: '
      '${header.error}\n';
  stderr.write(report);
  return WorkerResponse(
    exitCode: 1,
    output: report,
    requestId: header.requestId,
  );
}

/// Writes responses one at a time: an `IOSink` rejects an add while a flush is
/// pending.
Future<void> Function(WorkerResponse) _serialWriter(IOSink output) {
  var writes = Future<void>.value();
  return (WorkerResponse response) {
    final Future<void> turn = writes.then((_) async {
      output.add(response.write());
      await output.flush();
    });
    writes = turn;
    return turn;
  };
}

/// One request being served: its cancel signal and whether it was answered.
typedef _Job = ({
  int requestId,
  Completer<void> cancelled,
  bool Function() isAnswered,
  bool Function() markAnswered,
});

_Job _createJob(int requestId) {
  var answered = false;
  return (
    requestId: requestId,
    cancelled: Completer<void>(),
    isAnswered: () => answered,
    markAnswered: () {
      if (answered) return false;
      answered = true;
      return true;
    },
  );
}

/// How long a worker waits with no request in flight before it runs its
/// idle step, [compactHeap] unless [serveWorker] is given another.
const Duration idleCompactDelay = Duration(seconds: 30);

/// The VM embedding API function [compactHeap] calls.
const String notifyDestroyedSymbol = 'Dart_NotifyDestroyed';

/// [notifyDestroyedSymbol] (or [symbol]) as exported by [runtime], or null
/// when [runtime] does not export it. Prints nothing either way.
void Function()? lookUpHeapCompaction(
  DynamicLibrary runtime, [
  String symbol = notifyDestroyedSymbol,
]) => runtime.providesSymbol(symbol)
    ? runtime.lookupFunction<Void Function(), void Function()>(symbol)
    : null;

final void Function()? _compaction = lookUpHeapCompaction(
  DynamicLibrary.executable(),
);

/// The share of a worker's memory (`VmRSS + VmSwap`) in swap above which
/// [compactHeap] leaves the heap alone. A judgement call, not a measurement.
const double swapSkipShare = 0.10;

/// Whether [status], the text of a Linux `/proc/<pid>/status`, shows more
/// than [swapSkipShare] of the process's memory in swap. False when either
/// field is missing.
bool swappedOut(String status) {
  final int? rss = _statusKb(status, 'VmRSS');
  final int? swap = _statusKb(status, 'VmSwap');
  if (rss == null || swap == null) return false;
  return swap > (rss + swap) * swapSkipShare;
}

int? _statusKb(String status, String field) {
  final Match? match = RegExp(
    '^$field:\\s+(\\d+) kB',
    multiLine: true,
  ).firstMatch(status);
  return match == null ? null : int.parse(match.group(1)!);
}

String _procStatus() {
  try {
    return File('/proc/self/status').readAsStringSync();
  } on Object {
    return '';
  }
}

var _skipReported = false;

/// Has the VM run a compacting collection and give back the pages it empties.
///
/// A worker that went idle keeps every heap page its last request touched: a
/// mark-sweep frees objects but not pages, and the VM's own idle collection
/// does not compact while its incremental compactor is on (the default). A
/// compaction moves what is alive together, so the emptied pages are unmapped.
///
/// It calls `Dart_NotifyDestroyed` of the VM's embedding API ("the embedder
/// expects the application's working set has recently shrunk significantly";
/// it needs a current isolate). A non-leaf FFI call runs on the isolate's own
/// thread, with the isolate entered and the thread moved to native state, so
/// the VM can collect there as it does inside any other native call.
/// `dartaotruntime` and `dart` export the function on Linux and macOS (every
/// supported SDK); where the runtime does not export it (Windows), this does
/// nothing and prints nothing.
///
/// On Linux it skips the compaction while [swappedOut] holds for the worker's
/// `/proc/self/status`: compacting a heap that is largely in swap reads it all
/// back into memory, and a request that arrives meanwhile waits seconds.
///
/// With [report] it writes
/// `idle-compact: rss <before> -> <after> MB in <ms> ms` to stderr, the
/// worker's log, as the `--worker-timing` lines do, and the first skip for
/// swap as `idle-compact: skipped, heap in swap`.
///
/// Returns `true` when compaction ran, or `false` when the runtime lacks
/// [notifyDestroyedSymbol] or Linux [swappedOut] skipped it.
bool compactHeap({bool report = false}) {
  final void Function()? compact = _compaction;
  if (compact == null) return false;
  if (Platform.isLinux && swappedOut(_procStatus())) {
    if (report && !_skipReported) {
      _skipReported = true;
      stderr.writeln('idle-compact: skipped, heap in swap');
    }
    return false;
  }
  if (!report) {
    compact();
    return true;
  }
  final int before = ProcessInfo.currentRss;
  final watch = Stopwatch()..start();
  compact();
  stderr.writeln(
    'idle-compact: rss ${before >> 20} -> ${ProcessInfo.currentRss >> 20} MB '
    'in ${watch.elapsedMilliseconds} ms',
  );
  return true;
}

const _idleVariable = 'RULES_DART_WORKER_IDLE_MS';

/// [delay], or the milliseconds that [_idleVariable] has in [environment] when
/// these are fewer. Anything else there is ignored, and 0, which would mean
/// that a worker never idles.
Duration shorterIdleDelay(Duration delay, {Map<String, String>? environment}) {
  final String? value = (environment ?? Platform.environment)[_idleVariable];
  final int? milliseconds = value == null ? null : int.tryParse(value);
  if (milliseconds == null || milliseconds <= 0) return delay;
  final shorter = Duration(milliseconds: milliseconds);
  return shorter < delay ? shorter : delay;
}

/// Answers every request read from [input] on [output] until [input] ends.
///
/// At most [maxConcurrent] requests run at once; the rest wait their turn.
/// A cancelled request is answered as cancelled at once, whether it waits or
/// runs, and a result that arrives after that is dropped. Every request is
/// answered exactly once, even one whose handler throws: a worker that closes
/// stdout without a `WorkResponse` fails the action with no diagnostics.
///
/// Once no request has been in flight for [idleDelay], [onIdle] runs, once
/// per idle spell ([compactHeap] by default, so an idle worker gives back the
/// heap pages its requests emptied).
///
/// [started] is when the program started, as its first request may wait since
/// then. Without it that request has no known arrival.
///
/// Only the driver in `//dart/private/late_read` sets [_idleVariable], as its
/// tests cannot wait for a real pause. [clock] and [startTimer] are for tests
/// that depend on no real time.
Future<void> serveWorker({
  required Stream<List<int>> input,
  required IOSink output,
  required WorkHandler handle,
  required int maxConcurrent,
  DateTime? started,
  WorkerSandbox? sandbox,
  Duration idleDelay = idleCompactDelay,
  void Function() onIdle = compactHeap,
  Duration clockOffset = Duration.zero,
  DateTime Function() clock = wallNow,
  Timer Function(Duration duration, void Function() callback) startTimer =
      Timer.new,
}) async {
  final DateTime Function() now = workerClock(clockOffset, clock);
  final Duration pause = shorterIdleDelay(idleDelay);
  final jobs = <int, _Job>{};
  final running = <Future<void>>{};
  final arrivals = Arrivals(started ?? _longAgo);
  final WorkerSandbox place = sandbox ?? WorkerSandbox.current();
  final _Slots slots = _createSlots(maxConcurrent);
  final Future<void> Function(WorkerResponse) write = _serialWriter(output);
  Future<void> send(WorkerResponse response) {
    // Must stay on the unshifted wall clock so sentAfter never moves ahead of a late file.
    place.answering(clock());
    return write(response);
  }

  Timer? idle;
  var reading = true;
  Future<void> answer(_Job job, WorkerResponse response) async {
    if (!job.markAnswered()) return;
    jobs.remove(job.requestId);
    await send(response);
    if (reading && jobs.isEmpty && pause > Duration.zero) {
      idle?.cancel();
      idle = startTimer(pause, () {
        if (jobs.isNotEmpty) return;
        arrivals.begin(now());
        onIdle();
        arrivals.end(now());
        if (pause < idleDelay) stderr.writeln('worker: idle step');
      });
    }
  }

  Future<void> serve(_Job job, Uint8List frame, DateTime arrival) async {
    final cancelledResponse = WorkerResponse(
      exitCode: 0,
      output: '',
      requestId: job.requestId,
      wasCancelled: true,
    );
    unawaited(job.cancelled.future.then((_) => answer(job, cancelledResponse)));
    await slots.acquire();
    if (job.isAnswered()) {
      slots.release();
      return;
    }
    arrivals.begin(now());
    final Future<WorkResult> work = _guarded(
      handle,
      frame,
      job.cancelled.future,
      arrival,
    );
    try {
      final WorkResult? result = await Future.any<WorkResult?>([
        work,
        job.cancelled.future.then((_) => null),
      ]);
      if (result == null) return;
      await answer(
        job,
        WorkerResponse(
          exitCode: result.exitCode,
          output: result.output,
          requestId: job.requestId,
        ),
      );
    } finally {
      // The slot is the handler's until it returns, also when a cancel
      // answered the request first: a handler that does not stop on cancel
      // keeps running, and the next request may not run beside it.
      unawaited(
        work.whenComplete(() {
          arrivals.end(now());
          slots.release();
        }),
      );
    }
  }

  void track(Future<void> task) {
    running.add(task);
    unawaited(task.whenComplete(() => running.remove(task)));
  }

  await for (final Uint8List frame in WorkerFrames(input)) {
    final DateTime arrival = place.sentAfter ?? arrivals.seen(now());
    idle?.cancel();
    final _Header header = _peekHeader(frame);
    if (header.error != null) {
      // Not a job: its id may belong to a request in flight.
      track(send(_malformedResponse(frame, header)));
      continue;
    }
    if (header.cancel) {
      final _Job? job = jobs[header.requestId];
      if (job != null && !job.cancelled.isCompleted) job.cancelled.complete();
      continue;
    }
    final _Job job = _createJob(header.requestId);
    jobs[job.requestId] = job;
    track(serve(job, frame, arrival));
  }
  reading = false;
  idle?.cancel();
  await Future.wait(running.toList());
}

Future<WorkResult> _guarded(
  WorkHandler handle,
  Uint8List frame,
  Future<void> cancelled,
  DateTime arrival,
) async {
  try {
    return await handle(frame, cancelled, arrival);
  } on Object catch (error, stack) {
    final report = 'worker: $error\n$stack\n';
    stderr.write(report);
    return (exitCode: 1, output: report);
  }
}

/// A counting semaphore: `acquire` waits until fewer than the limit are held.
typedef _Slots = ({Future<void> Function() acquire, void Function() release});

_Slots _createSlots(int maxConcurrent) {
  var free = maxConcurrent;
  final waiting = <Completer<void>>[];
  return (
    acquire: () {
      if (free > 0) {
        free--;
        return Future<void>.value();
      }
      final waiter = Completer<void>();
      waiting.add(waiter);
      return waiter.future;
    },
    release: () {
      if (waiting.isEmpty) {
        free++;
      } else {
        waiting.removeAt(0).complete();
      }
    },
  );
}
