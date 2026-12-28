/// Unit tests for `app_archive.dart` and the listing it checks.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../app_archive.dart';
import '../zip_reader.dart';
import '../zip_writer.dart';

ZipItem _file(String path) =>
    (path: path, isDirectory: false, linkTarget: null);
ZipItem _folder(String path) =>
    (path: path, isDirectory: true, linkTarget: null);
ZipItem _link(String path, String target) =>
    (path: path, isDirectory: false, linkTarget: target);

Matcher _refuses(String why) => throwsA(
  isA<FormatException>().having((e) => e.message, 'message', contains(why)),
);

void main() {
  group('checkArchiveItems', () {
    void refused(String name, List<ZipItem> items, String why) => test(
      'refuses $name',
      () => expect(() => checkArchiveItems(items), _refuses(why)),
    );
    void passes(String name, List<ZipItem> items) =>
        test('lets $name pass', () => checkArchiveItems(items));

    passes('the links of a framework', [
      _folder('My.app/'),
      _file('My.app/Contents/MacOS/My'),
      for (final f in ['FlutterMacOS', 'App']) ...[
        _file('My.app/Contents/Frameworks/$f.framework/Versions/A/$f'),
        _file(
          'My.app/Contents/Frameworks/$f.framework/Versions/A/Resources/Info.plist',
        ),
        _link('My.app/Contents/Frameworks/$f.framework/Versions/Current', 'A'),
        _link(
          'My.app/Contents/Frameworks/$f.framework/$f',
          'Versions/Current/$f',
        ),
        _file(
          'My.app/Contents/Frameworks/$f.framework/Versions/A/_CodeSignature/CodeResources',
        ),
        _link(
          'My.app/Contents/Frameworks/$f.framework/_CodeSignature',
          'Versions/Current/_CodeSignature',
        ),
        _link(
          'My.app/Contents/Frameworks/$f.framework/Resources',
          'Versions/Current/Resources',
        ),
      ],
    ]);
    passes('a link up to another folder of the app', [
      _file('My.app/Contents/Resources/a'),
      _link('My.app/Contents/MacOS/a', '../Resources/a'),
    ]);
    passes('the same folder listed twice', [
      _folder('My.app/'),
      _folder('My.app/'),
    ]);

    refused('an absolute link', [_link('My.app/a', '/b')], 'absolute');
    refused('a link to a drive', [_link('My.app/a', r'C:\b')], 'absolute');
    refused('an empty link', [_link('My.app/a', '')], 'no usable target');
    refused('a link out of the app', [
      _link('My.app/Contents/a', '../../b'),
    ], 'outside');
    refused('a link out of the archive', [_link('a', '../b')], 'outside');
    refused('a link that leaves through another link', [
      _link('My.app/Contents/x/up', '..'),
      _link('My.app/Contents/a', 'x/up/../../b'),
    ], 'outside');
    refused('a link to a link that leaves', [
      _link('My.app/a', 'b'),
      _link('My.app/b', '../c'),
    ], 'outside');
    refused('links in a circle', [
      _link('My.app/a', 'b'),
      _link('My.app/b', 'a'),
    ], 'never ends');
    refused('a file below a link', [
      _link('My.app/a', 'b'),
      _file('My.app/a/c'),
    ], 'also a folder');
    refused('a file below a link of another case', [
      _link('My.app/A', 'b'),
      _file('My.app/a/c'),
    ], 'also a folder');
    refused('a link that is listed as a folder too', [
      _link('My.app/a', 'b'),
      _folder('My.app/a/'),
    ], 'also a folder');
    refused('a name that appears twice', [
      _file('My.app/a'),
      _file('My.app/a'),
    ], 'twice');
    refused('two names that are one on a Mac', [
      _file('My.app/a'),
      _file('My.app/A'),
    ], 'twice');
    for (final path in ['../a', 'My.app/../../a', '/a', r'\a', 'C:/a', '']) {
      refused('the path "$path"', [_file(path)], 'Unsafe');
    }
  });

  group('listZipItems', () {
    Uint8List archive() => encodeDeterministicZip([
      ZipEntry(path: 'My.app/', data: Uint8List(0), isDirectory: true),
      ZipEntry(path: 'My.app/one', data: utf8.encode('1' * 100)),
      ZipEntry(
        path: 'My.app/two',
        data: utf8.encode('one'),
        isSymlink: true,
      ),
    ]);

    /// The [nth] place where [name] stands in [bytes].
    int find(Uint8List bytes, String name, int nth) {
      var at = -1;
      for (var i = 0; i <= nth; i++) {
        at = latin1.decode(bytes).indexOf(name, at + 1);
      }
      return at;
    }

    test('lists files, folders and links', () {
      expect(listZipItems(archive()), [
        _folder('My.app/'),
        _file('My.app/one'),
        _link('My.app/two', 'one'),
      ]);
    });

    test('refuses an entry with another name of its own', () {
      final Uint8List bytes = archive();
      bytes[find(bytes, 'one', 0)] = 0x78;
      expect(() => listZipItems(bytes), _refuses('disagree'));
    });

    test('refuses an entry with another size of its own', () {
      final Uint8List bytes = archive();
      bytes[find(bytes, 'My.app/one', 0) - 12]++;
      expect(() => listZipItems(bytes), _refuses('disagree'));
    });

    test('refuses an entry with another method of its own', () {
      final Uint8List bytes = archive();
      bytes[find(bytes, 'My.app/one', 0) - 22] ^= 8;
      expect(() => listZipItems(bytes), _refuses('disagree'));
    });

    test('refuses an entry that the list does not name', () {
      final Uint8List bytes = archive();
      final int list = find(bytes, 'PK\x01\x02', 0);
      final int second = find(bytes, 'PK\x01\x02', 1);
      final int third = find(bytes, 'PK\x01\x02', 2);
      final int end = find(bytes, 'PK\x05\x06', 0);
      for (final (int from, int to) in [
        (list, second),
        (second, third),
        (third, end),
      ]) {
        final shorter = Uint8List.fromList([
          ...bytes.sublist(0, from),
          ...bytes.sublist(to),
        ]);
        final int at = shorter.length - 22;
        shorter[at + 8] = shorter[at + 10] = 2;
        expect(() => listZipItems(shorter), throwsFormatException);
      }
    });

    test('refuses a list that is longer than its count', () {
      final Uint8List bytes = archive();
      final int at = bytes.length - 22;
      bytes[at + 8] = bytes[at + 10] = 2;
      expect(() => listZipItems(bytes), _refuses('does not end'));
    });

    test('refuses a list that runs into the end record', () {
      final Uint8List bytes = archive();
      bytes[find(bytes, 'PK\x01\x02', 2) + 32] = 1;
      expect(() => listZipItems(bytes), _refuses('does not end'));
    });

    test('refuses an archive that is cut off', () {
      final Uint8List bytes = archive();
      expect(
        () => listZipItems(
          Uint8List.fromList(bytes.sublist(find(bytes, 'PK\x01\x02', 1))),
        ),
        throwsFormatException,
      );
    });

    test('reads sizes that follow the data', () {
      final Uint8List bytes = archive();
      final int list = find(bytes, 'PK\x01\x02', 0);
      final int entry = find(bytes, 'My.app/two', 0) - 30;
      // The last entry gets a descriptor of 16 bytes behind it.
      final streamed = Uint8List.fromList([
        ...bytes.sublist(0, list),
        ...ascii.encode('PK\x07\x08'),
        ...bytes.sublist(entry + 14, entry + 26),
        ...bytes.sublist(list),
      ]);
      streamed[entry + 6] |= 0x08;
      streamed.fillRange(entry + 14, entry + 26, 0);
      final int end = streamed.length - 22;
      ByteData.sublistView(
        streamed,
      ).setUint32(end + 16, list + 16, Endian.little);
      expect(listZipItems(streamed), hasLength(3));
    });
  });
}
