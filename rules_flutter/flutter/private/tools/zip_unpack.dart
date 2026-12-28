/// Writes the files of an archive to the disk and checks that all arrived.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'chmod.dart' as chmodlib;
import 'zip_reader.dart';
import 'zip_writer.dart' show CrcAndSizeSink;

/// Bytes read back at a time, so that a large file never sits in memory.
const int _chunk = 1024 * 1024;

/// Most bytes of a link or of the extended attributes of a file, which are read
/// into memory. An icon is the largest that Mac tools keep there.
const int _smallEntry = 16 * _chunk;

/// Writes the file [entry] to [path], a part at a time, with its executable
/// bit.
void writeZipFile(ZipRawEntry entry, String path) {
  if (entry.method == 0) {
    File(path).writeAsBytesSync(entry.rawData);
  } else {
    final RandomAccessFile file = File(path).openSync(mode: FileMode.write);
    try {
      inflateInChunks(entry.rawData, _FileSink(file));
    } finally {
      file.closeSync();
    }
  }
  if (entry.isExecutable && !Platform.isWindows) {
    chmodlib.chmodFile(path, 0x1ed); // rwxr-xr-x
  }
}

/// The content of [entry]. Throws a [FormatException] when it is not small,
/// whatever the archive lists as its size.
Uint8List readZipContent(ZipRawEntry entry) {
  final sink = _SmallSink(entry);
  entry.method == 0
      ? sink.add(entry.rawData)
      : inflateInChunks(entry.rawData, sink);
  return sink.bytes.takeBytes();
}

/// The target of the link [entry].
String readZipLink(ZipRawEntry entry) => utf8.decode(readZipContent(entry));

/// Throws a [FileSystemException] unless every file and link that the archive
/// [zipBytes] lists is on the disk with the listed size and CRC-32.
///
/// [pathOf] gives the path of an entry, or null for one that is not wanted. At
/// least one must be wanted, so that a check of nothing never passes.
/// The bytes are read back from the disk, whichever tool wrote them.
void checkUnpacked(Uint8List zipBytes, String? Function(String name) pathOf) {
  var checked = 0;
  for (final ZipRawEntry entry in readZipRawEntries(zipBytes)) {
    if (entry.isDirectory) continue;
    final String? path = pathOf(entry.path);
    if (path == null) continue;
    checked++;
    final sink = CrcAndSizeSink();
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.link) {
      sink.add(utf8.encode(Link(path).targetSync()));
    } else if (type == FileSystemEntityType.file) {
      _readInto(File(path), sink);
    } else {
      throw FileSystemException('Not unpacked: "${entry.path}"', path);
    }
    final String? wrong = entry.isSymlink != (type == FileSystemEntityType.link)
        ? 'is not the same kind'
        : sink.totalLength != entry.uncompressedSize
        ? 'has ${sink.totalLength} of ${entry.uncompressedSize} bytes'
        : sink.crc32Value != entry.crc
        ? 'has other content (its checksum differs)'
        : null;
    if (wrong != null) {
      throw FileSystemException(
        'Not unpacked as the archive lists it: "${entry.path}" $wrong',
        path,
      );
    }
  }
  if (checked == 0) {
    throw const FileSystemException('No file of the archive was unpacked');
  }
}

void _readInto(File file, Sink<List<int>> out) {
  final RandomAccessFile input = file.openSync();
  try {
    final buffer = Uint8List(_chunk);
    for (int n = input.readIntoSync(buffer); n > 0;) {
      out.add(Uint8List.sublistView(buffer, 0, n));
      n = input.readIntoSync(buffer);
    }
  } finally {
    input.closeSync();
  }
}

class _SmallSink implements Sink<List<int>> {
  _SmallSink(this._entry);

  final ZipRawEntry _entry;
  final BytesBuilder bytes = BytesBuilder();

  @override
  void add(List<int> data) {
    if (bytes.length + data.length > _smallEntry) {
      throw FormatException(
        'ZIP entry has more than ${_smallEntry ~/ _chunk} MiB, too much for a '
        'link or extended attributes: "${_entry.path}"',
      );
    }
    bytes.add(data);
  }

  @override
  void close() {}
}

class _FileSink implements Sink<List<int>> {
  _FileSink(this._file);

  final RandomAccessFile _file;

  @override
  void add(List<int> data) => _file.writeFromSync(data);

  @override
  void close() {}
}
