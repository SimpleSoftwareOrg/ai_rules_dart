/// Unit tests for `user_path.dart`: each spelling against its result, for
/// Windows and for Linux and macOS, whatever system runs them.
library;

import 'dart:io';

import 'package:test/test.dart';

import '../user_path.dart';
import 'one_folder_disk.dart';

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

  test('compares folders, not texts', () {
    final Directory temp = Directory.systemTemp.createTempSync('user_path_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final String real = normalizePath(temp.resolveSymbolicLinksSync());
    for (final folder in ['a/ws/.git', 'b/ws/.git', 'c']) {
      Directory('$real/$folder').createSync(recursive: true);
    }
    final String ws = normalizePath('$real/a/ws');
    final String same = normalizePath('$real/b/ws');
    IOOverrides.runWithIOOverrides(() {
      expect(isSameFolder(ws, same), isTrue);
      expect(isSameFolder(ws, normalizePath('$real/b')), isFalse);
      expect(isInSameFolder(same, ws), isTrue);
      expect(isInSameFolder(normalizePath('$same/new/folder'), ws), isTrue);
      expect(isInSameFolder(ws, normalizePath('$real/b')), isTrue);
      expect(isInSameFolder(normalizePath('$real/b/new'), ws), isFalse);
      expect(isInSameFolder(normalizePath('$real/c'), ws), isFalse);
      final String git = normalizePath('$same/.git/new');
      expect(isInGitFolder(git, workspace: ws), isTrue);
      expect(isInGitFolder(same, workspace: ws), isFalse);
    }, OneFolderDisk(normalizePath('$real/a'), normalizePath('$real/b')));
    expect(isSameFolder(ws, same), isFalse);
    // Without a disk to ask, the text decides.
    final String missing = normalizePath('$real/missing');
    expect(isSameFolder(missing, normalizePath('$missing/.')), isTrue);
    expect(isTopOfDisk('/', workspace: missing), isTrue);
  });

  test('knows a .git folder by its name', () {
    final Directory temp = Directory.systemTemp.createTempSync('user_path_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final String real = normalizePath(temp.resolveSymbolicLinksSync());
    for (final MapEntry(key: name, value: want) in {
      '.git': true,
      'a/.git/b/c': true,
      '.GIT/new': true,
      '.git./new': true,
      '.github/new': false,
      'a.git/new': false,
      'git/new': false,
    }.entries) {
      final String path = normalizePath('$real/$name');
      expect(isInGitFolder(path, workspace: '$real/ws'), want, reason: name);
    }
    // Below the workspace only the part below it counts.
    for (final MapEntry(key: name, value: want) in {
      '.git/wt/app/dist': false,
      '.git/wt/app/.git/new': true,
      '.git/wt/app2': true,
      '.git/hooks': true,
    }.entries) {
      final String path = normalizePath('$real/$name');
      final workspace = '$real/.git/wt/app';
      expect(isInGitFolder(path, workspace: workspace), want, reason: name);
    }
  });

  test('knows the top of the disk of the workspace', () {
    final Directory temp = Directory.systemTemp.createTempSync('user_path_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final String real = normalizePath(temp.resolveSymbolicLinksSync());
    final String ws = normalizePath('$real/ws');
    final String top = normalizePath('$real/top');
    // The whole path of the workspace once more below `top`.
    final String again = normalizePath(
      '$top/${ws.replaceFirst(RegExp('^[A-Za-z]:'), '')}',
    );
    Directory(ws).createSync();
    Directory(again).createSync(recursive: true);
    IOOverrides.runWithIOOverrides(() {
      expect(isTopOfDisk(top, workspace: ws), isTrue);
      expect(isTopOfDisk('/', workspace: ws), isTrue);
      expect(isTopOfDisk(ws, workspace: ws), isFalse);
      expect(isTopOfDisk(real, workspace: ws), isFalse);
    }, OneFolderDisk(ws, again));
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
