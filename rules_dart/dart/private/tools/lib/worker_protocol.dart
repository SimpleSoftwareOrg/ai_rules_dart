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
  final h = Uint32List.fromList(const [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, //
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]);
  final w = Uint32List(64);
  final int length = message.length;
  final int whole = length & ~63;
  _sha256Blocks(h, w, ByteData.sublistView(message), whole);
  // What is left of the message, the end bit and the length in bits.
  final tail = Uint8List(length - whole < 56 ? 64 : 128)
    ..setRange(0, length - whole, message, whole)
    ..[length - whole] = 0x80;
  final last = ByteData.sublistView(tail)
    ..setUint64(tail.length - 8, length * 8);
  _sha256Blocks(h, w, last, tail.length);
  final out = ByteData(32);
  for (var i = 0; i < 8; i++) {
    out.setUint32(i * 4, h[i]);
  }
  return out.buffer.asUint8List();
}

/// Adds the first [length] bytes of [data], whole blocks, to the state [h],
/// with [w] as scratch.
///
/// A 32-bit word doubled into both halves of a 64-bit one (`x | x << 32`)
/// rotates by a shift. What that leaves above 32 bits is cut off where a
/// word is kept: by the typed lists, and by the mask of `a` and `e`.
void _sha256Blocks(Uint32List h, Uint32List w, ByteData data, int length) {
  final Uint32List k = _sha256K;
  for (var block = 0; block < length; block += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = data.getUint32(block + i * 4);
    }
    for (var i = 16; i < 64; i++) {
      final int x = w[i - 15];
      final int y = w[i - 2];
      final int xx = x | (x << 32);
      final int yy = y | (y << 32);
      w[i] =
          w[i - 16] +
          w[i - 7] +
          ((xx >>> 7) ^ (xx >>> 18) ^ (x >>> 3)) +
          ((yy >>> 17) ^ (yy >>> 19) ^ (y >>> 10));
    }
    int a = h[0], b = h[1], c = h[2], d = h[3];
    int e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var i = 0; i < 64; i++) {
      final int ee = e | (e << 32);
      final int aa = a | (a << 32);
      final int t1 =
          hh +
          ((ee >>> 6) ^ (ee >>> 11) ^ (ee >>> 25)) +
          (g ^ (e & (f ^ g))) +
          k[i] +
          w[i];
      final int t2 =
          ((aa >>> 2) ^ (aa >>> 13) ^ (aa >>> 22)) + ((a & b) | (c & (a | b)));
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
    h[5] += f;
    h[6] += g;
    h[7] += hh;
  }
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
