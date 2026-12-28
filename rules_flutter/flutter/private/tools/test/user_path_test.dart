/// Unit tests for `user_path.dart`: each spelling against its result, for
/// Windows and for Linux and macOS, whatever system runs them.
library;

import 'dart:io';

import 'package:test/test.dart';

import '../user_path.dart';

/// Typed in `D:\work\app` on Windows; null where the spelling is refused.
const _windows = <String, String?>{
  'out': r'D:\work\app\out',
  r'out\a/b': r'D:\work\app\out\a\b',
  './out/.': r'D:\work\app\out',
  '../out': r'D:\work\out',
  r'..\..\..\out': r'D:\out',
  r'D:\out': r'D:\out',
  'd:/out/': r'd:\out',
  r'C:\a\..\b': r'C:\b',
  '/out': r'D:\out',
  r'\out': r'D:\out',
  '/': r'D:\',
  r'C:\': r'C:\',
  'C:/..': r'C:\',
  r'\\server\share\out': r'\\server\share\out',
  '//server/share/out': r'\\server\share\out',
  r'\\server\share': r'\\server\share\',
  r'\\server\share\..\..\x': r'\\server\share\x',
  r'\\?\D:\out': r'D:\out',
  r'\\?\D:': r'D:\',
  '//?/D:/out': r'D:\out',
  r'\\.\D:\out': r'D:\out',
  r'\??\D:\out': r'D:\out',
  r'\\?\UNC\server\share\out': r'\\server\share\out',
  r'\\?\unc\server\share': r'\\server\share\',
  'C:': null,
  'C:out': null,
  '/C:/out': null,
  'out:x': null,
  '//': null,
  r'\\server': null,
  r'\\server\..\out': null,
  r'\\?\Volume{0}\out': null,
  r'\\.\pipe\out': null,
};

/// Typed in `/work/app` on Linux or macOS.
const _posix = <String, String?>{
  'out': '/work/app/out',
  './out/.': '/work/app/out',
  '../out': '/work/out',
  '../../../out': '/out',
  '/out/': '/out',
  '/a/../b': '/b',
  '/': '/',
  '//': '/',
  '//out': '/out',
  '/..': '/',
  r'a\b': '/work/app/a/b',
  'out:x': '/work/app/out:x',
  r'\\server\share\out': null,
};

void main() {
  void check(Map<String, String?> table, {required bool windows}) {
    final from = windows ? r'D:\work\app' : '/work/app';
    for (final MapEntry(key: typed, value: want) in table.entries) {
      test('$typed is ${want ?? 'refused'}', () {
        String resolve() =>
            resolveTypedPath(typed, from: from, windows: windows);
        expect(resolve, want == null ? throwsFormatException : returnsNormally);
        if (want != null) {
          expect(resolve(), want);
          expect(normalizePath(want, windows: windows), want);
        }
      });
    }
  }

  group('on Windows', () => check(_windows, windows: true));
  group('on Linux and macOS', () => check(_posix, windows: false));

  test('a folder from the root is on the share that it was typed in', () {
    expect(
      resolveTypedPath('/out', from: r'\\server\share\app', windows: true),
      r'\\server\share\out',
    );
  });

  test('knows the top of a disk and of a share', () {
    for (final top in ['C:/', r'\\?\C:\', r'\\server\share', '/', r'C:\a\..']) {
      expect(isTopFolder(top, windows: true), isTrue, reason: top);
    }
    expect(isTopFolder(r'\\server\share\a', windows: true), isFalse);
    expect(isTopFolder('.', windows: true), isFalse);
    expect(isTopFolder('//', windows: false), isTrue);
    expect(isTopFolder('/a', windows: false), isFalse);
  });

  test('compares places, not spellings', () {
    expect(isSamePath(r'C:\App\', '//?/c:/app', windows: true), isTrue);
    expect(isSamePath('/tmp/App', '/tmp/app', windows: false), isFalse);
    expect(isInFolder(r'c:\app\a', r'C:\App', windows: true), isTrue);
    expect(isInFolder(r'C:\App', r'C:\App', windows: true), isTrue);
    expect(isInFolder(r'C:\App2', r'C:\App', windows: true), isFalse);
    expect(isInFolder('/a', '/', windows: false), isTrue);
  });

  group('followLinks', () {
    late Directory temp;
    late String real;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('user_path_test_');
      real = normalizePath(temp.resolveSymbolicLinksSync());
      Directory('${temp.path}/target').createSync();
      Link('${temp.path}/link').createSync('${temp.path}/target');
    });
    tearDown(() => temp.deleteSync(recursive: true));

    test('sees a link behind a missing folder and ..', () {
      for (final typed in ['link', 'missing/../link', 'missing/a/../../link']) {
        expect(
          followLinks('${temp.path}/$typed'),
          normalizePath('$real/target'),
          reason: typed,
        );
      }
      expect(
        followLinks('${temp.path}/link/new/folder'),
        normalizePath('$real/target/new/folder'),
      );
    });

    test('refuses a link to nothing', () {
      Directory('${temp.path}/target').deleteSync();
      expect(() => followLinks('${temp.path}/link/x'), throwsFormatException);
    });
  });
}
