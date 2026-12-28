/// Tests writing the files of an archive and checking that all arrived.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../zip_reader.dart';
import '../zip_unpack.dart';
import '../zip_writer.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('zip_unpack_test_'));
  tearDown(() => dir.deleteSync(recursive: true));

  final Uint8List zip = encodeDeterministicZip([
    ZipEntry(path: 'file', data: utf8.encode('content')),
    ZipEntry(path: 'link', data: utf8.encode('./file'), isSymlink: true),
  ]);

  void unpack() {
    File('${dir.path}/file').writeAsStringSync('content');
    Link('${dir.path}/link').createSync('./file');
  }

  void check() => checkUnpacked(zip, (name) => '${dir.path}/$name');

  Matcher complains(Object about) => throwsA(
    isA<FileSystemException>().having((e) => e.message, 'message', about),
  );

  test('a complete copy passes', () {
    unpack();
    check();
  });

  test('a missing file is noticed, unless it is not wanted', () {
    unpack();
    File('${dir.path}/file').deleteSync();
    expect(check, complains('Not unpacked: "file"'));
    checkUnpacked(zip, (name) => name == 'file' ? null : '${dir.path}/$name');
  });

  test('a file of another size is noticed, whatever its checksum', () {
    final Uint8List archive = encodeDeterministicZip([
      ZipEntry(path: 'file', data: utf8.encode('content'), crc32Override: 0),
    ]);
    final file = File('${dir.path}/file')..writeAsStringSync('');
    expect(
      () => checkUnpacked(archive, (_) => file.path),
      complains(
        'Not unpacked as the archive lists it: "file" has 0 of 7 bytes',
      ),
    );
  });

  test('other bytes of the same number are noticed', () {
    unpack();
    File('${dir.path}/file').writeAsStringSync('CONTENT');
    expect(check, complains(contains('"file" has other content')));
  });

  test('a file in place of a link is noticed', () {
    unpack();
    Link('${dir.path}/link').deleteSync();
    File('${dir.path}/link').writeAsStringSync('./file');
    expect(check, complains(contains('"link" is not the same kind')));
  });

  test('a check of nothing does not pass', () {
    expect(
      () => checkUnpacked(zip, (_) => null),
      complains(contains('No file')),
    );
  });

  test('a link to another place is noticed', () {
    unpack();
    Link('${dir.path}/link')
      ..deleteSync()
      ..createSync('here');
    expect(check, complains(contains('"link"')));
  });

  test('a file above the limit for memory arrives whole', () {
    final large = Uint8List(streamingFileThreshold + 1);
    // Bytes that hardly compress, so that the packed file has several parts.
    final random = Random(1);
    for (var i = 0; i < 3 * 1024 * 1024; i++) {
      large[i] = random.nextInt(256);
    }
    final Uint8List archive = encodeDeterministicZip([
      ZipEntry(path: 'large', data: large),
    ]);
    final path = '${dir.path}/large';
    writeZipFile(readZipRawEntries(archive).single, path);
    checkUnpacked(archive, (_) => path);
    expect(File(path).lengthSync(), large.length);
  });

  test('a UTF-8 name is read as such without the mark for it', () {
    final Uint8List archive = encodeDeterministicZip([
      ZipEntry(path: 'é', data: utf8.encode('content')),
    ]);
    final int list = ByteData.sublistView(
      archive,
      archive.length - 22,
    ).getUint32(16, Endian.little);
    archive[list + 9] = 0;
    expect(readZipRawEntries(archive).single.path, 'é');
  });
}
