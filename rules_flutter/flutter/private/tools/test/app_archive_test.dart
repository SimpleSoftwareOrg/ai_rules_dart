/// Unit tests for `app_archive.dart`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../app_archive.dart';
import '../zip_writer.dart';

ZipEntry _file(String path, [String data = 'x']) =>
    ZipEntry(path: path, data: utf8.encode(data));
ZipEntry _folder(String path) =>
    ZipEntry(path: path, data: Uint8List(0), isDirectory: true);
ZipEntry _attributes(String path, [String name = 'com.apple.quarantine']) =>
    ZipEntry(
      path: path,
      data: Uint8List.fromList([0, 5, 0x16, 7, ...ascii.encode(name), 0xff]),
    );
ZipEntry _link(String path, String target) =>
    ZipEntry(path: path, data: utf8.encode(target), isSymlink: true);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('app_archive_test_'));
  tearDown(() => dir.deleteSync(recursive: true));

  void refusesBytes(Uint8List archive, String why, {bool written = false}) {
    expect(
      () => unpackApp(archive, dir),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains(why),
        ),
      ),
    );
    expect(dir.listSync(), written ? isNotEmpty : isEmpty);
  }

  /// [written]: the check after unpacking refuses it, not the one before.
  void refused(
    String name,
    List<ZipEntry> entries,
    String why, {
    bool written = false,
  }) => test(
    'refuses $name',
    () => refusesBytes(encodeDeterministicZip(entries), why, written: written),
  );

  test('unpacks files, folders, links and the executable bit', () {
    const versions = 'My.app/Contents/Frameworks/App.framework/Versions';
    final Directory app = unpackApp(
      encodeDeterministicZip([
        _folder('My.app/'),
        _folder('My.app/Contents/Empty/'),
        // Links come before what they point to.
        _link('$versions/Current', 'A'),
        _link(
          'My.app/Contents/Frameworks/App.framework/App',
          'Versions/Current/App',
        ),
        _link(
          'My.app/Contents/Resources/up',
          '../Frameworks/App.framework/App',
        ),
        _link('My.app/Contents/gone', 'Resources/not_there'),
        _file('$versions/A/App', 'framework'),
        ZipEntry(
          path: 'My.app/Contents/MacOS/My app é',
          data: utf8.encode('program'),
          isExecutable: true,
        ),
      ]),
      dir,
      note: fail,
    );
    expect(app.path, '${dir.path}/My.app');
    expect(dir.listSync(), hasLength(1));
    final contents = '${app.path}/Contents';
    expect(Directory('$contents/Empty').existsSync(), isTrue);
    expect(
      Link('$contents/Resources/up').targetSync(),
      '../Frameworks/App.framework/App',
    );
    expect(Link('$contents/gone').targetSync(), 'Resources/not_there');
    final program = File('$contents/MacOS/My app é');
    expect(program.readAsStringSync(), 'program');
    if (!Platform.isWindows) {
      expect(File('$contents/Resources/up').readAsStringSync(), 'framework');
      expect(program.statSync().mode & 0x1ff, 0x1ed);
    }
  });

  test('writes the links after all files', () {
    final Uint8List archive = encodeDeterministicZip([
      _link('My.app/link', 'file'),
      // No disk takes a name this long, so the writing stops here.
      _file('My.app/${'x' * 300}'),
    ]);
    expect(() => unpackApp(archive, dir), throwsA(isA<IOException>()));
    expect(dir.listSync(recursive: true).whereType<Link>(), isEmpty);
  });

  group('names', () {
    for (final path in [
      'My.app/../../a',
      'My.app//a',
      'My.app/./a',
      r'My.app/a\b',
      'My.app/a\x01',
      'My.app/a\x7f',
    ]) {
      refused('the path ${jsonEncode(path)}', [_file(path)], 'unsafe path');
    }
    refused('an absolute path', [_file('/My.app/a')], 'unsafe path');
    refused('a path that starts with a drive', [
      _file('My.app/C:a'),
    ], 'unsafe path');
    refused('a second app', [
      _file('My.app/a'),
      _file('Other.app/a'),
    ], 'more than one app: My.app, Other.app');
    refused('a second app with an ending in capitals', [
      _file('My.app/a'),
      _file('Other.APP/a'),
    ], 'more than one app: My.app, Other.APP');
    refused('an archive without an app', [_file('My/a')], 'no app');
    refused('an app that is not a folder', [_file('My.app')], 'no app');
    refused('an archive with nothing in it', [], 'no app');
    refused('a link that is a folder too', [
      ZipEntry(
        path: 'My.app/a/',
        data: utf8.encode('b'),
        isSymlink: true,
      ),
    ], 'a folder and something else');
    refused('a link without a target that is a folder too', [
      ZipEntry(path: 'My.app/a/', data: Uint8List(0), isSymlink: true),
    ], 'no target');
    refused('a folder with content', [
      ZipEntry(path: 'My.app/a/', data: utf8.encode('b'), isDirectory: true),
    ], 'a folder and something else');
    refused('a file below a link', [
      _link('My.app/a', 'b'),
      _file('My.app/a/c'),
    ], 'also a folder');
    refused('a file below a link, whatever the case of its letters', [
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
    refused('two names that differ in case only', [
      _file('My.app/a'),
      _file('My.app/A'),
    ], 'twice');
  });

  group('extended attributes', () {
    test('are left out in both forms, and counted', () {
      final lines = <String>[];
      final Directory app = unpackApp(
        encodeDeterministicZip([
          _attributes('._My.app'),
          _file('My.app/Contents/a'),
          _attributes('My.app/Contents/._a'),
          _attributes('__MACOSX/._My.app'),
          _attributes('__MACOSX/My.app/Contents/._a'),
        ]),
        dir,
        note: lines.add,
      );
      expect(Directory('${app.path}/Contents').listSync(), hasLength(1));
      expect(dir.listSync(), hasLength(1));
      expect(lines, ['extended attributes left out: 4']);
    });
    test('are known by their content', () {
      final Directory app = unpackApp(
        encodeDeterministicZip([
          _file('My.app/a'),
          _file('My.app/._a', 'a file of the app'),
          _file('My.app/._b', ''),
          ZipEntry(path: 'My.app/b', data: _attributes('b').data),
        ]),
        dir,
        note: fail,
      );
      expect(app.listSync(), hasLength(4));
    });
    for (final path in [
      '._My.app',
      'My.app/Contents/Helpers/._run',
      '__MACOSX/My.app/Contents/Helpers/._run',
      '__MACOSX/my.app/Contents/Helpers/._run',
      '__MACOSX/Other/._run',
    ]) {
      refused(
        'the signature in $path',
        [
          _file('My.app/Contents/Helpers/run'),
          _attributes(path, 'com.apple.cs.CodeSignature'),
        ],
        'The signature of '
            '"${path.replaceFirst('__MACOSX/', '').replaceFirst('._', '')}"',
      );
    }
  });

  test('refuses a link or attributes too large to read into memory', () {
    final large = Uint8List(17 << 20)..setAll(0, [0, 5, 0x16, 7]);
    for (final stored in [false, true]) {
      for (final link in [false, true]) {
        final Uint8List archive = encodeDeterministicZip([
          _file('My.app/a'),
          ZipEntry(
            path: 'My.app/._a',
            data: large,
            isSymlink: link,
            storeOnly: stored,
            // The list says that it is small.
            uncompressedSizeOverride: stored ? null : 5,
          ),
        ]);
        refusesBytes(archive, 'more than 16 MiB');
      }
    }
  });

  group('beside the app', () {
    test('files are left out, with a line that names them', () {
      final lines = <String>[];
      unpackApp(
        encodeDeterministicZip([
          _folder('Symbols/'),
          _file('Symbols/a.symbols'),
          _file('Symbols/b.symbols'),
          _link('Other.app', 'My.app'),
          _attributes('Symbols/._a', 'com.apple.cs.CodeSignature'),
          _file('My.app/a'),
        ]),
        dir,
        note: lines.add,
      );
      expect(dir.listSync().single.path, endsWith('My.app'));
      expect(lines, [
        'extended attributes left out: 1',
        'files beside My.app left out: 3 (Other.app, Symbols)',
      ]);
    });
    refused('an unsafe path', [
      _file('My.app/a'),
      _file('Symbols/../../a'),
    ], 'unsafe path');
    refused('a link that leads out', [
      _file('My.app/a'),
      _link('Symbols/a', '../b'),
    ], 'outside');
    refused('a link out of the archive', [
      _file('My.app/a'),
      _link('a', '../b'),
    ], 'outside');
    refused('a file of another size', [
      _file('My.app/a'),
      ZipEntry(
        path: 'readme',
        data: utf8.encode('x' * 100),
        uncompressedSizeOverride: 5,
      ),
    ], 'other content');
    for (final stored in [false, true]) {
      refused('a damaged file, stored: $stored', [
        _file('My.app/a'),
        ZipEntry(
          path: 'readme',
          data: utf8.encode('x' * 100),
          storeOnly: stored,
          crc32Override: 1,
        ),
      ], 'other content');
    }
  });

  test('compares what it wrote with the list', () {
    expect(
      () => unpackApp(
        encodeDeterministicZip([
          ZipEntry(path: 'My.app/a', data: utf8.encode('x'), crc32Override: 1),
        ]),
        dir,
      ),
      throwsA(isA<FileSystemException>()),
    );
  });

  group('links', () {
    refused('one without a target', [_link('My.app/a', '')], 'no target');
    refused('an absolute one', [_link('My.app/a', '/b')], 'absolute');
    refused('one to a drive', [_link('My.app/a', 'C:/b')], 'absolute');
    refused('one with a backslash', [
      _link('My.app/a', r'b\c'),
    ], 'unsafe target');
    refused('one with a control character', [
      _link('My.app/a', 'b\x01'),
    ], 'unsafe target');
    refused('one out of the app', [
      _link('My.app/Contents/a', '../../b'),
    ], 'outside');
    refused(
      'one that the disk does not keep in the app',
      [
        _link('My.app/Contents/x/up', '..'),
        _link('My.app/Contents/a', 'x/up/../../b'),
      ],
      'outside',
      written: true,
    );
    refused(
      'one that goes back from a name that is not there',
      [_file('My.app/a'), _link('My.app/b', 'c/../a')],
      'not there',
      written: true,
    );
    refused(
      'links in a circle',
      [_link('My.app/a', 'b'), _link('My.app/b', 'a')],
      'never ends',
      written: true,
    );
  });

  group('archives', () {
    final Uint8List archive = encodeDeterministicZip([
      _file('My.app/one'),
      _file('My.app/two'),
    ]);
    final end = ByteData.sublistView(archive, archive.length - 22);
    final int list = end.getUint32(16, Endian.little);

    Uint8List changed(int at, int to) => Uint8List.fromList(archive)..[at] = to;

    test('refuses a list that is longer than its count', () {
      refusesBytes(changed(archive.length - 12, 1), 'does not end');
    });
    test('refuses a list that is shorter than its count', () {
      expect(
        () => unpackApp(changed(archive.length - 12, 3), dir),
        throwsFormatException,
      );
    });
    test('refuses an encrypted entry', () {
      refusesBytes(changed(list + 8, 1), 'Encrypted');
    });
    test('refuses a compression that it does not know', () {
      refusesBytes(changed(list + 10, 12), 'Unsupported');
    });
    test('reads a UTF-8 name that has no mark for it', () {
      final Uint8List accented = encodeDeterministicZip([_file('My.app/é')]);
      final int at = ByteData.sublistView(
        accented,
        accented.length - 22,
      ).getUint32(16, Endian.little);
      accented[at + 9] = 0;
      unpackApp(accented, dir);
      expect(File('${dir.path}/My.app/é').existsSync(), isTrue);
    });
  });
}
