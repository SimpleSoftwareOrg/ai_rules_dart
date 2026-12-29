// The source text of a program's libraries, beside the kernels that hold none.
//
// A debug program carries the text of its sources: a debugger shows it, and a
// failed `assert` quotes its condition from it. The VM decodes every byte of it
// when it loads the program, so a program that does not need the text (a test)
// links kernels without it. A module's kernels are therefore written with an
// empty text and their line starts, the texts lie in one file beside them, and
// the link puts them in for the programs that ask.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _magic = 0x52445431; // "RDT1"
const int _componentTag = 0x90ABCDEF;

/// Writes [texts], the text of each file URI of a module, to [path].
void writeKernelTexts(String path, Map<Uri, Uint8List> texts) =>
    File(path).writeAsBytesSync(kernelTextsOf(texts));

/// The bytes [writeKernelTexts] writes for [texts].
Uint8List kernelTextsOf(Map<Uri, Uint8List> texts) {
  final out = BytesBuilder(copy: false);
  void u32(int v) => out.add(Uint8List(4)..buffer.asByteData().setUint32(0, v));
  u32(_magic);
  u32(texts.length);
  texts.forEach((uri, text) {
    final List<int> name = utf8.encode('$uri');
    u32(name.length);
    out.add(name);
    u32(text.length);
    out.add(text);
  });
  return out.takeBytes();
}

/// The texts in the file [bytes] that [writeKernelTexts] wrote, by URI.
Map<String, Uint8List> readKernelTexts(Uint8List bytes, String path) {
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 8 || data.getUint32(0) != _magic) {
    throw FormatException('kernel_link: $path holds no source texts.');
  }
  final texts = <String, Uint8List>{};
  var at = 8;
  Uint8List next() {
    final int length = data.getUint32(at);
    final part = Uint8List.sublistView(bytes, at + 4, at + 4 + length);
    at += 4 + length;
    return part;
  }

  for (int i = data.getUint32(4); i > 0; i--) {
    texts[String.fromCharCodes(next())] = next();
  }
  return texts;
}

int _u32(Uint8List b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

void _setU32(Uint8List b, int o, int v) {
  b[o] = v >> 24;
  b[o + 1] = v >> 16;
  b[o + 2] = v >> 8;
  b[o + 3] = v;
}

/// [c], one kernel component, as chunks that hold the text [textOf] gives for
/// each file that has line starts and no text.
///
/// Only the source table and the offsets of what follows it change
/// (`pkg/kernel/binary.md`), so the result has the bytes the kernel would have
/// been written with, had it carried the text.
List<Uint8List> withKernelTexts(
  Uint8List c,
  Uint8List? Function(String uri) textOf,
) {
  final int n = c.length;
  if (n < 16 || _u32(c, 0) != _componentTag || _u32(c, n - 4) != n) {
    throw const FormatException('kernel_link: a kernel is not one component.');
  }
  final int libraries = _u32(c, n - 8);
  final int index = n - (9 + libraries + 3) * 4;
  final int table = _u32(c, index);
  final int constants = _u32(c, index + 4);
  final int count = _u32(c, table);
  final int entries = constants - count * 4;
  var o = 0;
  int uint30() {
    final int b = c[o++];
    if (b & 0x80 == 0) return b;
    if (b & 0x40 == 0) return ((b & 0x3F) << 8) | c[o++];
    o += 3;
    return ((b & 0x3F) << 24) | (c[o - 3] << 16) | (c[o - 2] << 8) | c[o - 1];
  }

  final chunks = <Uint8List>[];
  final offsets = Uint8List(count * 4);
  var from = 0;
  var grown = 0;
  for (var i = 0; i < count; i++) {
    final int start = o = _u32(c, entries + i * 4);
    _setU32(offsets, i * 4, start + grown);
    final int length = uint30();
    final uri = o;
    o += length;
    final at = o;
    if (uint30() != 0 || uint30() == 0) continue;
    final Uint8List? text = textOf(
      String.fromCharCodes(Uint8List.sublistView(c, uri, uri + length)),
    );
    if (text == null || text.isEmpty) continue;
    final Uint8List size = _uint30(text.length);
    chunks
      ..add(Uint8List.sublistView(c, from, at))
      ..add(size)
      ..add(text);
    from = at + 1;
    grown += size.length + text.length - 1;
  }
  if (grown == 0) return [c];

  // The link table: pairs of numbers, then zeros to the next multiple of 8.
  final int link = _u32(c, index + 12);
  final int payloads = _u32(c, index + 16);
  o = link;
  for (int names = 2 * uint30(); names > 0; names--) {
    final int b = c[o];
    o += b < 0x80 ? 1 : (b < 0xC0 ? 2 : 4);
  }
  final linkEnd = o;
  final int newPayloads = (linkEnd + grown + 7) & ~7;
  final int moved = newPayloads - payloads;
  final int newIndexOffset = _u32(c, index + 28) + moved;
  final int fields = n - index;
  final int size = (newIndexOffset + fields + 7) & ~7;
  final tail = Uint8List(size - newIndexOffset);
  final int f = tail.length - fields;
  tail.setRange(f, tail.length, c, index);
  for (final i in const [1, 2, 3]) {
    _setU32(tail, f + i * 4, _u32(c, index + i * 4) + grown);
  }
  for (final i in const [4, 5, 6, 7]) {
    _setU32(tail, f + i * 4, _u32(c, index + i * 4) + moved);
  }
  _setU32(tail, tail.length - 4, size);
  return chunks
    ..add(Uint8List.sublistView(c, from, entries))
    ..add(offsets)
    ..add(Uint8List.sublistView(c, constants, linkEnd))
    ..add(Uint8List(newPayloads - linkEnd - grown))
    ..add(Uint8List.sublistView(c, payloads, _u32(c, index + 28)))
    ..add(tail);
}

Uint8List _uint30(int v) => v < 0x80
    ? Uint8List.fromList([v])
    : v < 0x4000
    ? Uint8List.fromList([(v >> 8) | 0x80, v & 0xFF])
    : Uint8List.fromList([
        (v >> 24) | 0xC0,
        (v >> 16) & 0xFF,
        (v >> 8) & 0xFF,
        v & 0xFF,
      ]);
