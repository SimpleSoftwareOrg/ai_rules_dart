/// Unit tests for `desktop_export.dart`.
///
/// Tagged `runfiles`: `desktop_export.dart` imports `package:runfiles`,
/// which Bazel supplies via `@rules_dart//dart/runfiles` on its `dart_test`.
@Tags(['runfiles'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../chmod.dart';
import '../desktop_export.dart';
import '../user_path.dart';
import '../zip_writer.dart';
import 'one_folder_disk.dart';

ExportConfig _config({
  required String platform,
  String cpu = 'x64',
  String mode = 'release',
  String flavor = '',
  String appName = 'my_app',
  String packageDir = '',
  String destAttr = '',
  String refusal = '',
}) {
  return ExportConfig(
    platform: platform,
    cpu: cpu,
    mode: mode,
    flavor: flavor,
    appName: appName,
    packageDir: packageDir,
    destAttr: destAttr,
    bundleRlocation: '_main/bundle',
    refusal: refusal,
  );
}

/// A disk with its own rules for names, below [folder].
base class _OtherDisk extends IOOverrides {
  _OtherDisk(this.folder);

  final String folder;

  String _onDisk(String path) {
    if (!path.startsWith('$folder/')) return path;
    String key(String name) => name.replaceAll('e\u0301', '\u00e9');
    return super
        .createDirectory(folder)
        .listSync(followLinks: false)
        .map((entity) => entity.path)
        .firstWhere((other) => key(other) == key(path), orElse: () => path);
  }

  @override
  File createFile(String path) => super.createFile(_onDisk(path));

  @override
  Link createLink(String path) => super.createLink(_onDisk(path));

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) =>
      super.fseGetTypeSync(_onDisk(path), followLinks);
}

/// A disk that does not delete the first link that it is asked to.
base class _StuckLinkDisk extends IOOverrides {
  bool stuck = false;

  @override
  Link createLink(String path) => _StuckLink(super.createLink(path), this);
}

class _StuckLink implements Link {
  _StuckLink(this._link, this._disk);

  final Link _link;
  final _StuckLinkDisk _disk;

  @override
  void createSync(String target, {bool recursive = false}) =>
      _link.createSync(target, recursive: recursive);

  @override
  bool existsSync() => _link.existsSync();

  @override
  String targetSync() => _link.targetSync();

  @override
  void deleteSync({bool recursive = false}) {
    if (_disk.stuck) return _link.deleteSync(recursive: recursive);
    _disk.stuck = true;
    throw FileSystemException('cannot be deleted', _link.path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('defaultExportRelativePath', () {
    test('computes stock Linux paths across CPUs, modes, and flavors', () {
      expect(
        defaultExportRelativePath(_config(platform: 'linux')),
        'build/linux/x64/release/bundle',
      );
      expect(
        defaultExportRelativePath(
          _config(platform: 'linux', cpu: 'arm64', mode: 'debug'),
        ),
        'build/linux/arm64/debug/bundle',
      );
      expect(
        defaultExportRelativePath(
          _config(platform: 'linux', mode: 'profile', flavor: 'pro'),
        ),
        'build/linux/x64/profile-pro/bundle',
      );
    });

    test('computes stock Windows paths across CPUs, modes, and flavors', () {
      expect(
        defaultExportRelativePath(_config(platform: 'windows')),
        'build/windows/x64/runner/Release',
      );
      expect(
        defaultExportRelativePath(
          _config(platform: 'windows', cpu: 'arm64', mode: 'debug'),
        ),
        'build/windows/arm64/runner/Debug',
      );
      expect(
        defaultExportRelativePath(_config(platform: 'windows', flavor: 'paid')),
        'build/windows/x64/runner/Release-paid',
      );
    });

    test('computes stock macOS .app paths across modes and flavors', () {
      expect(
        defaultExportRelativePath(
          _config(platform: 'macos', appName: 'Runner'),
        ),
        'build/macos/Build/Products/Release/Runner.app',
      );
      expect(
        defaultExportRelativePath(
          _config(
            platform: 'macos',
            mode: 'profile',
            flavor: 'dev',
            appName: 'Runner.app',
          ),
        ),
        'build/macos/Build/Products/Profile-dev/Runner.app',
      );
    });
  });

  group('resolveExportDest safety', () {
    late Directory tmpDir;
    late Directory wsDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('desktop_export_dest_test_');
      wsDir = Directory('${tmpDir.path}/ws')..createSync(recursive: true);
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('resolves package-relative default inside workspace', () {
      final String dest = resolveExportDest(
        config: _config(platform: 'linux', packageDir: 'apps/client'),
        workspaceDir: wsDir.path,
      );
      expect(
        dest.replaceAll(r'\', '/'),
        endsWith('/ws/apps/client/build/linux/x64/release/bundle'),
      );
    });

    test('refuses destinations outside workspace unless --dest is passed', () {
      expect(
        () => resolveExportDest(
          config: _config(platform: 'linux', destAttr: '../../outside'),
          workspaceDir: wsDir.path,
        ),
        throwsFormatException,
      );

      final outside = '${tmpDir.path}/outside';
      final String allowed = resolveExportDest(
        config: _config(platform: 'linux'),
        workspaceDir: wsDir.path,
        cliDest: outside,
      );
      expect(
        allowed.replaceAll(r'\', '/'),
        '${tmpDir.resolveSymbolicLinksSync().replaceAll(r'\', '/')}/outside',
      );
    });

    test('takes a path from the root of the drive for what it is', () {
      expect(
        resolveExportDest(
          config: _config(platform: 'linux'),
          workspaceDir: wsDir.path,
          cliDest: '/not_there/app',
        ),
        Platform.isWindows
            ? '${wsDir.path.substring(0, 2)}\\not_there\\app'
            : '/not_there/app',
      );
    });

    test('refuses workspace root and filesystem root even with --dest', () {
      expect(
        () => resolveExportDest(
          config: _config(platform: 'linux'),
          workspaceDir: wsDir.path,
          cliDest: '.',
        ),
        throwsFormatException,
      );
      expect(
        () => resolveExportDest(
          config: _config(platform: 'linux'),
          workspaceDir: wsDir.path,
          cliDest: '/',
        ),
        throwsFormatException,
      );
      expect(
        () => resolveExportDest(
          config: _config(platform: 'linux'),
          workspaceDir: wsDir.path,
          cliDest: '.git/hooks',
        ),
        throwsFormatException,
      );
    });
  });

  group('resolveExportDest follows links', () {
    late Directory tmpDir;
    late String root;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('desktop_export_link_test_');
      root = tmpDir.resolveSymbolicLinksSync();
      for (final folder in [
        'ws/.git/hooks',
        'ws/out',
        'outside',
        'git/hooks',
      ]) {
        Directory('$root/$folder').createSync(recursive: true);
      }
      final String top = Platform.isWindows ? root.substring(0, 3) : '/';
      for (final MapEntry(key: name, value: target) in {
        'top': top,
        'self': '$root/ws',
        'git': '$root/ws/.git',
        'outside': '$root/outside',
        'inside': '$root/ws/out',
      }.entries) {
        Link('$root/ws/$name').createSync(target);
      }
    });
    tearDown(() => tmpDir.deleteSync(recursive: true));

    /// The answer for [dest], as `--dest` or as the attribute of the rule.
    String resolve(String dest, {required bool cli, String workspace = 'ws'}) =>
        resolveExportDest(
          config: _config(platform: 'linux', destAttr: cli ? '' : dest),
          workspaceDir: '$root/$workspace',
          cliDest: cli ? dest : null,
        ).replaceAll(r'\', '/');

    Matcher refuses(String why) => throwsA(
      isA<FormatException>().having((e) => e.message, 'message', contains(why)),
    );

    for (final MapEntry(key: dest, value: why) in {
      'top': 'filesystem root',
      'self': 'workspace root',
      'git': '.git directory',
      'git/hooks/new': '.git directory',
      'missing/../top': 'filesystem root',
      'missing/../self': 'workspace root',
      'missing/../git/hooks': '.git directory',
    }.entries) {
      test('$dest is refused', () {
        expect(() => resolve(dest, cli: true), refuses(why));
        expect(() => resolve(dest, cli: false), refuses(why));
      });
    }

    test('a link out of the workspace is taken from --dest alone', () {
      final String want = '$root/outside/new'.replaceAll(r'\', '/');
      for (final dest in ['outside/new', 'missing/../outside/new']) {
        expect(resolve(dest, cli: true), want);
        expect(() => resolve(dest, cli: false), refuses('outside workspace'));
      }
    });

    test('a link in the workspace is followed', () {
      final String want = '$root/ws/out/new'.replaceAll(r'\', '/');
      expect(resolve('inside/new', cli: false), want);
      expect(resolve('missing/../inside/new', cli: false), want);
    });

    test('never writes into a .git folder', () {
      Directory('$root/other/.git/hooks').createSync(recursive: true);
      for (final dest in [
        '$root/other/.git',
        '$root/other/.git/hooks/new',
        '$root/other/new/.git/new',
      ]) {
        expect(() => resolve(dest, cli: true), refuses('.git directory'));
      }
      // A worktree can lie in a .git folder itself.
      Directory('$root/other/.git/wt/app').createSync(recursive: true);
      const app = 'other/.git/wt/app';
      final String dist = '$root/$app/dist'.replaceAll(r'\', '/');
      expect(resolve('dist', cli: true, workspace: app), dist);
      expect(resolve('dist', cli: false, workspace: app), dist);
      expect(
        () => resolve('$root/other/.git/hooks', cli: true, workspace: app),
        refuses('.git directory'),
      );
      final String near = '$root/other/.github'.replaceAll(r'\', '/');
      expect(resolve(near, cli: true), near);
    });

    test('a .git folder counts as typed and as followed', () {
      Directory('$root/linked/app').createSync(recursive: true);
      Link('$root/linked/.git').createSync('$root/git');
      Directory('$root/kept').createSync();
      Link('$root/ws/.git/kept').createSync('$root/kept');
      for (final (dest, workspace) in [
        ('.git/hooks', 'linked'),
        ('$root/linked/.git/hooks', 'linked/app'),
        ('.git/kept/new', 'ws'),
      ]) {
        for (final cli in [true, false]) {
          expect(
            () => resolve(dest, cli: cli, workspace: workspace),
            refuses('.git directory'),
          );
        }
      }
    });

    test('compares folders, not texts', () {
      Directory('$root/again/.git').createSync(recursive: true);
      String again(String below) => normalizePath('$root/again$below');
      IOOverrides.runWithIOOverrides(() {
        expect(() => resolve(again(''), cli: true), refuses('workspace root'));
        expect(
          () => resolve(again('/.git/new'), cli: true),
          refuses('.git directory'),
        );
        expect(
          resolve(again('/new'), cli: false),
          again('/new').replaceAll(r'\', '/'),
        );
      }, OneFolderDisk(normalizePath('$root/ws'), again('')));

      // The top of a disk has the whole path of the workspace below it.
      final String ws = normalizePath('$root/ws');
      final String below = normalizePath(
        '$root/disk/${ws.replaceFirst(RegExp('^[A-Za-z]:'), '')}',
      );
      Directory(below).createSync(recursive: true);
      IOOverrides.runWithIOOverrides(
        () => expect(
          () => resolve(normalizePath('$root/disk'), cli: true),
          refuses('filesystem root'),
        ),
        OneFolderDisk(ws, below),
      );
    });
  });

  group('executeExport behavior', () {
    late Directory tmpDir;
    late Directory wsDir;
    late Directory srcDir;
    late String manifestDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('desktop_export_exec_test_');
      wsDir = Directory('${tmpDir.path}/ws')..createSync(recursive: true);
      srcDir = Directory('${tmpDir.path}/src')..createSync(recursive: true);
      manifestDir = '${tmpDir.path}/manifests';
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test(
      'makes copied files writable, preserves exec bit and symlinks, and prunes only stale exported files',
      () {
        final exe = File('${srcDir.path}/my_app')
          ..writeAsStringSync('#!/bin/sh\necho hi\n');
        final asset = File('${srcDir.path}/data/flutter_assets/old.txt')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('old asset');
        final sym = Link('${srcDir.path}/lib/libapp.so')
          ..parent.createSync(recursive: true)
          ..createSync('libapp.so.1');
        File('${srcDir.path}/lib/libapp.so.1').writeAsStringSync('elf');

        if (!Platform.isWindows) {
          Process.runSync('chmod', ['0555', exe.path]);
          Process.runSync('chmod', ['0444', asset.path]);
        }
        expect(sym.existsSync(), isTrue);

        final ExportConfig cfg = _config(platform: 'linux');
        final outBuf = StringBuffer();
        final String dest = executeExport(
          config: cfg,
          bundlePath: srcDir.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
          out: outBuf,
        );
        expect(outBuf.toString().trim(), dest);

        final exportedExe = File('$dest/my_app');
        final exportedAsset = File('$dest/data/flutter_assets/old.txt');
        final exportedSym = Link('$dest/lib/libapp.so');
        expect(exportedExe.existsSync(), isTrue);
        expect(exportedAsset.readAsStringSync(), 'old asset');
        expect(
          FileSystemEntity.typeSync(exportedSym.path, followLinks: false),
          FileSystemEntityType.link,
        );
        expect(exportedSym.targetSync(), 'libapp.so.1');

        if (!Platform.isWindows) {
          final int exeMode = exportedExe.statSync().mode & 0x1FF;
          final int assetMode = exportedAsset.statSync().mode & 0x1FF;
          expect(exeMode & 0x80, isNonZero, reason: 'exe must be writable');
          expect(exeMode & 0x49, isNonZero, reason: 'exe bit preserved');
          expect(assetMode & 0x80, isNonZero, reason: 'asset must be writable');
          expect(assetMode & 0x49, 0, reason: 'non-exec stays non-exec');
        }

        // User-added file in destination folder must survive subsequent exports.
        final userFile = File('$dest/data/flutter_assets/user_custom.txt')
          ..writeAsStringSync('keep me');

        // Remove old.txt from source and add new.txt; re-export.
        asset.deleteSync();
        File(
          '${srcDir.path}/data/flutter_assets/new.txt',
        ).writeAsStringSync('new asset');
        executeExport(
          config: cfg,
          bundlePath: srcDir.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        );

        expect(exportedAsset.existsSync(), isFalse);
        expect(
          File('$dest/data/flutter_assets/new.txt').readAsStringSync(),
          'new asset',
        );
        expect(userFile.readAsStringSync(), 'keep me');
      },
    );

    test('a refused app is not exported, and nothing is written', () {
      final Directory workspace = Directory.systemTemp.createTempSync(
        'export_refused_',
      );
      addTearDown(() => workspace.deleteSync(recursive: true));
      final bundle = Directory(
        '${workspace.path}${Platform.pathSeparator}bundle',
      )..createSync();
      File('${bundle.path}/my_app').writeAsStringSync('debug');
      expect(
        () => executeExport(
          config: _config(
            platform: 'linux',
            refusal: '//:app is a debug build',
          ),
          bundlePath: bundle.path,
          workspaceDir: workspace.path,
        ),
        throwsA(
          isA<ExportRefused>().having(
            (e) => e.message,
            'message',
            '//:app is a debug build',
          ),
        ),
      );
      expect(workspace.listSync().single.uri, bundle.uri);
    });

    test('--dry-run prints plan and writes nothing to disk', () {
      File('${srcDir.path}/my_app').writeAsStringSync('bin');
      final outBuf = StringBuffer();
      final String dest = executeExport(
        config: _config(platform: 'windows'),
        bundlePath: srcDir.path,
        workspaceDir: wsDir.path,
        manifestDir: manifestDir,
        dryRun: true,
        out: outBuf,
      );
      expect(Directory(dest).existsSync(), isFalse);
      expect(Directory(manifestDir).existsSync(), isFalse);
      expect(outBuf.toString(), contains('Destination: $dest'));
      expect(outBuf.toString(), contains('dry-run'));
    });

    test('unpacks macOS .zip archive preserving symlinks and permissions', () {
      final zipFile = File('${tmpDir.path}/app.zip');
      zipFile.writeAsBytesSync(
        encodeDeterministicZip([
          ZipEntry(
            path: 'Runner.app/Contents/MacOS/Runner',
            data: utf8.encode('macho'),
            isExecutable: true,
          ),
          ZipEntry(
            path: 'Runner.app/Contents/Frameworks/Current',
            data: utf8.encode('A'),
            isSymlink: true,
          ),
          ZipEntry(
            path: 'Runner.app/Contents/Info.plist',
            data: utf8.encode('<plist/>'),
          ),
        ]),
      );

      final String dest = executeExport(
        config: _config(platform: 'macos', appName: 'Runner'),
        bundlePath: zipFile.path,
        workspaceDir: wsDir.path,
        manifestDir: manifestDir,
      );
      expect(
        File('$dest/Contents/MacOS/Runner').readAsStringSync(),
        'macho',
      );
      expect(
        FileSystemEntity.typeSync(
          '$dest/Contents/Frameworks/Current',
          followLinks: false,
        ),
        FileSystemEntityType.link,
      );
      expect(
        Link('$dest/Contents/Frameworks/Current').targetSync(),
        'A',
      );
      if (!Platform.isWindows) {
        final int binMode =
            File('$dest/Contents/MacOS/Runner').statSync().mode & 0x1FF;
        expect(binMode & 0x80, isNonZero);
        expect(binMode & 0x49, isNonZero);
      }
    });

    test(
      'rejects ZIP symlinks whose targets escape destDir or are absolute',
      () {
        final escapingZip = File('${tmpDir.path}/escape.zip');
        escapingZip.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(
              path: 'Runner.app/Contents/MacOS/Link',
              data: utf8.encode('../../../outside'),
              isSymlink: true,
            ),
          ]),
        );
        expect(
          () => executeExport(
            config: _config(platform: 'macos', appName: 'Runner'),
            bundlePath: escapingZip.path,
            workspaceDir: wsDir.path,
            manifestDir: manifestDir,
          ),
          throwsFormatException,
        );

        final absZip = File('${tmpDir.path}/abs.zip');
        absZip.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(
              path: 'Runner.app/Contents/MacOS/Link',
              data: utf8.encode('/etc/passwd'),
              isSymlink: true,
            ),
          ]),
        );
        expect(
          () => executeExport(
            config: _config(platform: 'macos', appName: 'Runner'),
            bundlePath: absZip.path,
            workspaceDir: wsDir.path,
            manifestDir: manifestDir,
          ),
          throwsFormatException,
        );
      },
    );

    test(
      'rejects ZIP entries writing through a symlink parent or colliding paths',
      () {
        final symlinkParentZip = File('${tmpDir.path}/sym_parent.zip');
        symlinkParentZip.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(
              path: 'Runner.app/Contents/Frameworks/Link',
              data: utf8.encode('Versions'),
              isSymlink: true,
            ),
            ZipEntry(
              path: 'Runner.app/Contents/Frameworks/Link/pwned.txt',
              data: utf8.encode('evil'),
            ),
          ]),
        );
        expect(
          () => executeExport(
            config: _config(platform: 'macos', appName: 'Runner'),
            bundlePath: symlinkParentZip.path,
            workspaceDir: wsDir.path,
            manifestDir: manifestDir,
          ),
          throwsFormatException,
        );

        final dupZip = File('${tmpDir.path}/dup.zip');
        dupZip.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(
              path: 'Runner.app/Contents/Info.plist',
              data: utf8.encode('one'),
            ),
            ZipEntry(
              path: 'Runner.app/Contents/Info.plist',
              data: utf8.encode('two'),
            ),
          ]),
        );
        expect(
          () => executeExport(
            config: _config(platform: 'macos', appName: 'Runner'),
            bundlePath: dupZip.path,
            workspaceDir: wsDir.path,
            manifestDir: manifestDir,
          ),
          throwsFormatException,
        );

        final String destPath = resolveExportDest(
          config: _config(platform: 'macos', appName: 'Runner'),
          workspaceDir: wsDir.path,
        );
        final outsideDir = Directory('${tmpDir.path}/outside_target')
          ..createSync(recursive: true);
        Link('$destPath/Contents/MacOS')
          ..parent.createSync(recursive: true)
          ..createSync(outsideDir.path);
        final diskSymlinkZip = File('${tmpDir.path}/disk_sym_parent.zip');
        diskSymlinkZip.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(
              path: 'Runner.app/Contents/MacOS/Runner',
              data: utf8.encode('bin'),
            ),
          ]),
        );
        expect(
          () => executeExport(
            config: _config(platform: 'macos', appName: 'Runner'),
            bundlePath: diskSymlinkZip.path,
            workspaceDir: wsDir.path,
            manifestDir: manifestDir,
          ),
          throwsFormatException,
        );
        expect(File('${outsideDir.path}/Runner').existsSync(), isFalse);
      },
    );

    test('exports a file too large to hold in memory', () {
      final large = Uint8List(streamingFileThreshold + 1)..last = 1;
      final zipFile = File('${tmpDir.path}/app.zip')
        ..writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(path: 'my_app.app/Contents/large', data: large),
          ]),
        );
      final String dest = executeExport(
        config: _config(platform: 'macos'),
        bundlePath: zipFile.path,
        workspaceDir: wsDir.path,
        manifestDir: manifestDir,
      );
      expect(File('$dest/Contents/large').lengthSync(), large.length);
    });

    test('keeps the app when a file is not what the archive lists', () {
      final zipFile = File('${tmpDir.path}/app.zip');
      String export(String content, {int? crc}) {
        zipFile.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(
              path: 'my_app.app/Contents/file',
              data: utf8.encode(content),
              crc32Override: crc,
            ),
          ]),
        );
        return executeExport(
          config: _config(platform: 'macos'),
          bundlePath: zipFile.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        );
      }

      final String dest = export('good');
      expect(() => export('damaged', crc: 1), throwsA(isA<IOException>()));
      expect(File('$dest/Contents/file').readAsStringSync(), 'good');
      export('new');
      expect(File('$dest/Contents/file').readAsStringSync(), 'new');
    });

    test('names the archive that it refuses, and leaves nothing behind', () {
      final zipFile = File('${tmpDir.path}/app.zip')
        ..writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(path: '../file', data: utf8.encode('content')),
          ]),
        );
      expect(
        () => executeExport(
          config: _config(platform: 'macos', destAttr: 'out/my_app.app'),
          bundlePath: zipFile.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(startsWith('refusing to unpack '), contains('app.zip: ')),
          ),
        ),
      );
      expect(Directory('${wsDir.path}/out').listSync(), isEmpty);
    });

    test('keeps its result when its working folder cannot be deleted', () {
      final zipFile = File('${tmpDir.path}/app.zip')
        ..writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(path: 'my_app.app/file', data: utf8.encode('content')),
          ]),
        );
      final out = StringBuffer();
      final locked = <Directory>[];
      addTearDown(() {
        for (final folder in locked) {
          chmodFile(folder.path, 0x1ed);
        }
      });
      String export() => executeExport(
        config: _config(platform: 'macos', destAttr: 'out/my_app.app'),
        bundlePath: zipFile.path,
        workspaceDir: wsDir.path,
        manifestDir: manifestDir,
        out: out,
        onChange: () {
          final Directory working = Directory('${wsDir.path}/out')
              .listSync()
              .whereType<Directory>()
              .lastWhere((d) => d.path.contains('.flutter_export_'));
          final folder = Directory('${working.path}/locked')..createSync();
          File('${folder.path}/file').createSync();
          chmodFile(folder.path, 0x16d); // r-xr-xr-x
          locked.add(folder);
        },
      );
      final String dest = export();
      expect(File('$dest/file').readAsStringSync(), 'content');
      expect('$out', contains('could not delete the working folder "'));
      expect('$out', endsWith('$dest\n'));

      // The error of an export that failed stays the one to read.
      chmodFile(locked.single.path, 0x1ed);
      locked.single.parent.deleteSync(recursive: true);
      locked.clear();
      File('$dest/file').deleteSync();
      Directory('$dest/file').createSync();
      expect(
        export,
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.message,
            'message',
            contains('Refusing to overwrite existing directory'),
          ),
        ),
      );
      expect(locked, hasLength(1));
    }, testOn: '!windows');

    test('says what it leaves out, and when it begins to change files', () {
      final zipFile = File('${tmpDir.path}/app.zip');
      final out = StringBuffer();
      var changed = false;
      String export(String beside) {
        zipFile.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(path: 'my_app.app/file', data: utf8.encode('content')),
            ZipEntry(path: beside, data: utf8.encode('content')),
          ]),
        );
        return executeExport(
          config: _config(platform: 'macos'),
          bundlePath: zipFile.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
          out: out,
          onChange: () => changed = true,
        );
      }

      expect(() => export('my_app.app//file'), throwsFormatException);
      expect(changed, isFalse);
      final String dest = export('Symbols/a');
      expect(changed, isTrue);
      expect(Directory(dest).listSync(), hasLength(1));
      expect(
        '$out',
        'flutter_desktop_export: files beside my_app.app left out: 1 (Symbols)\n'
            '$dest\n',
      );
    });

    test('changes nothing when a file has a name that it cannot export', () {
      File('${srcDir.path}/C:x').writeAsStringSync('content');
      final ExportConfig cfg = _config(platform: 'linux');
      expect(
        () => executeExport(
          config: cfg,
          bundlePath: srcDir.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
          onChange: () => fail('changed the target'),
        ),
        throwsFormatException,
      );
      // Windows takes it for the stream of a file.
    }, testOn: '!windows');

    test('exports to another disk, where only the target can be written', () {
      final Directory disk = Directory('/dev/shm').createTempSync('export_');
      final parent = Directory('${disk.path}/parent');
      addTearDown(() {
        chmodFile(parent.path, 0x1ed);
        disk.deleteSync(recursive: true);
      });
      final dest = Directory('${parent.path}/my_app.app')
        ..createSync(recursive: true);
      File('${dest.path}/program').writeAsStringSync('old');
      chmodFile(parent.path, 0x16d); // r-xr-xr-x
      final zipFile = File('${tmpDir.path}/app.zip')
        ..writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(
              path: 'my_app.app/program',
              data: utf8.encode('new'),
              isExecutable: true,
            ),
          ]),
        );
      executeExport(
        config: _config(platform: 'macos'),
        bundlePath: zipFile.path,
        workspaceDir: wsDir.path,
        manifestDir: manifestDir,
        cliDest: dest.path,
      );
      final program = File('${dest.path}/program');
      expect(program.readAsStringSync(), 'new');
      expect(program.statSync().mode & 0x1ff, 0x1ed);
    }, testOn: 'linux');

    test('compares the exported files with the archive', () {
      final target = Directory('${wsDir.path}/my_app.app')..createSync();
      final zipFile = File('${tmpDir.path}/app.zip');
      void export(String second) {
        zipFile.writeAsBytesSync(
          encodeDeterministicZip([
            ZipEntry(path: 'my_app.app/\u00e9', data: utf8.encode('content')),
            for (final name in ['link', second])
              ZipEntry(
                path: 'my_app.app/$name',
                data: utf8.encode('file'),
                isSymlink: true,
              ),
          ]),
        );
        IOOverrides.runWithIOOverrides(
          () => executeExport(
            config: _config(platform: 'macos', destAttr: 'my_app.app'),
            bundlePath: zipFile.path,
            workspaceDir: wsDir.path,
            manifestDir: manifestDir,
          ),
          _OtherDisk(target.path),
        );
      }

      expect(() => export('e\u0301'), throwsA(isA<FileSystemException>()));
      expect(target.listSync(followLinks: false).whereType<Link>(), isEmpty);
      export('e');
      expect(target.listSync(followLinks: false), hasLength(3));
    }, testOn: 'linux');

    group('between the unpacking and the target,', () {
      late Directory target;

      /// Exports three links and a file; [change] gets the unpacked file.
      void export(void Function(File file) change) {
        target = Directory('${wsDir.path}/my_app.app');
        final zipFile = File('${tmpDir.path}/app.zip')
          ..writeAsBytesSync(
            encodeDeterministicZip([
              ZipEntry(path: 'my_app.app/file', data: utf8.encode('content')),
              for (final name in ['a', 'b', 'c'])
                ZipEntry(
                  path: 'my_app.app/$name',
                  data: utf8.encode('file'),
                  isSymlink: true,
                ),
            ]),
          );
        executeExport(
          config: _config(platform: 'macos', destAttr: 'my_app.app'),
          bundlePath: zipFile.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
          onChange: () => change(
            wsDir
                .listSync(recursive: true, followLinks: false)
                .whereType<File>()
                .singleWhere((file) => file.path.endsWith('my_app.app/file')),
          ),
        );
      }

      test('misses a file that has another name now', () {
        expect(
          () => export((file) => file.renameSync('${file.path}2')),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.message,
              'message',
              contains('Not unpacked: "my_app.app/file"'),
            ),
          ),
        );
      });

      test('deletes the other links when one stays, and keeps the error', () {
        expect(
          () => IOOverrides.runWithIOOverrides(
            () => export((file) => file.writeAsStringSync('CONTENT')),
            _StuckLinkDisk(),
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.message,
              'message',
              contains('other content'),
            ),
          ),
        );
        expect(
          target.listSync(followLinks: false).whereType<Link>(),
          hasLength(1),
        );
      });
    }, testOn: '!windows');

    test('refuses to overwrite an existing untracked directory', () {
      File('${srcDir.path}/collision').writeAsStringSync('bundle file');
      final ExportConfig cfg = _config(platform: 'linux');
      final String dest = resolveExportDest(
        config: cfg,
        workspaceDir: wsDir.path,
      );
      final userDir = Directory('$dest/collision')..createSync(recursive: true);
      final userKeep = File('${userDir.path}/user.txt')
        ..writeAsStringSync('important');

      expect(
        () => executeExport(
          config: cfg,
          bundlePath: srcDir.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(userKeep.readAsStringSync(), 'important');

      final zipFile = File('${tmpDir.path}/collision.zip');
      zipFile.writeAsBytesSync(
        encodeDeterministicZip([
          ZipEntry(
            path: 'Runner.app/Contents/UserDir',
            data: utf8.encode('file'),
          ),
        ]),
      );
      final ExportConfig macCfg = _config(platform: 'macos', appName: 'Runner');
      final String macDest = resolveExportDest(
        config: macCfg,
        workspaceDir: wsDir.path,
      );
      final macUserKeep = File('$macDest/Contents/UserDir/keep.txt')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('keep');
      expect(
        () => executeExport(
          config: macCfg,
          bundlePath: zipFile.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(macUserKeep.readAsStringSync(), 'keep');
    });

    test(
      'follows top-level runfiles symlinks and handles trailing source slash',
      () {
        File('${srcDir.path}/my_app').writeAsStringSync('bin');
        final dirLink = Link('${tmpDir.path}/bundle_link')
          ..createSync(srcDir.path);
        final ExportConfig cfg = _config(platform: 'linux');
        final String destFromLink = executeExport(
          config: cfg,
          bundlePath: dirLink.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        );
        expect(File('$destFromLink/my_app').readAsStringSync(), 'bin');

        final String destFromSlash = executeExport(
          config: cfg,
          bundlePath: '${srcDir.path}/',
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        );
        expect(File('$destFromSlash/my_app').readAsStringSync(), 'bin');

        final zipFile = File('${tmpDir.path}/real_app.zip')
          ..writeAsBytesSync(
            encodeDeterministicZip([
              ZipEntry(
                path: 'Runner.app/',
                data: Uint8List(0),
                isDirectory: true,
              ),
              ZipEntry(
                path: 'Runner.app/Contents/Info.plist',
                data: utf8.encode('<plist/>'),
              ),
            ]),
          );
        final zipLink = Link('${tmpDir.path}/app_zip_link')
          ..createSync(zipFile.path);
        final String macDest = executeExport(
          config: _config(platform: 'macos', appName: 'Runner'),
          bundlePath: zipLink.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        );
        expect(
          File('$macDest/Contents/Info.plist').readAsStringSync(),
          '<plist/>',
        );
        expect(Directory('$macDest/Runner.app').existsSync(), isFalse);
      },
    );

    test(
      'refuses to delete stale tracked entries through a symlinked parent directory',
      () {
        final tracked = File('${srcDir.path}/sub/old.txt')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('old');
        final ExportConfig cfg = _config(platform: 'linux');
        final String dest = executeExport(
          config: cfg,
          bundlePath: srcDir.path,
          workspaceDir: wsDir.path,
          manifestDir: manifestDir,
        );

        final outsideDir = Directory('${tmpDir.path}/outside_stale')
          ..createSync(recursive: true);
        final outsideFile = File('${outsideDir.path}/old.txt')
          ..writeAsStringSync('keep');
        Directory('$dest/sub').deleteSync(recursive: true);
        Link('$dest/sub').createSync(outsideDir.path);

        tracked.deleteSync();
        File('${srcDir.path}/new.txt').writeAsStringSync('new');
        expect(
          () => executeExport(
            config: cfg,
            bundlePath: srcDir.path,
            workspaceDir: wsDir.path,
            manifestDir: manifestDir,
          ),
          throwsFormatException,
        );
        expect(outsideFile.readAsStringSync(), 'keep');
      },
    );
  });
}
