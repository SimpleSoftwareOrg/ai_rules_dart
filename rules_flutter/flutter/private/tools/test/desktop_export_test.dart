import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../desktop_export.dart';
import '../zip_writer.dart';

ExportConfig _config({
  required String platform,
  String cpu = 'x64',
  String mode = 'release',
  String flavor = '',
  String appName = 'my_app',
  String packageDir = '',
  String destAttr = '',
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
  );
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
        throwsArgumentError,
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

    test('refuses workspace root and filesystem root even with --dest', () {
      expect(
        () => resolveExportDest(
          config: _config(platform: 'linux'),
          workspaceDir: wsDir.path,
          cliDest: '.',
        ),
        throwsArgumentError,
      );
      expect(
        () => resolveExportDest(
          config: _config(platform: 'linux'),
          workspaceDir: wsDir.path,
          cliDest: '/',
        ),
        throwsArgumentError,
      );
      expect(
        () => resolveExportDest(
          config: _config(platform: 'linux'),
          workspaceDir: wsDir.path,
          cliDest: '.git/hooks',
        ),
        throwsArgumentError,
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
  });
}
