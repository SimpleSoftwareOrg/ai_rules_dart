/// Unit tests for `flutter_dist.dart`.
///
/// Tagged `runfiles`: `flutter_dist.dart` imports `package:runfiles`,
/// which Bazel supplies via `@rules_dart//dart/runfiles` on its `dart_test`.
@Tags(['runfiles'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../flutter_dist.dart';
import '../sha256.dart';

void main() {
  late Directory tempRoot;
  late Directory workspace;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('flutter_dist_test_');
    workspace = Directory('${tempRoot.path}/ws')..createSync();
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  test(
    'stableArtifactName formats version with underscore and omits empty',
    () {
      expect(
        stableArtifactName(
          appName: 'my_app',
          key: 'linux',
          mode: 'release',
          buildName: '1.2.3',
          buildNumber: '45',
          extension: '',
        ),
        'my_app-linux-release-1.2.3_45',
      );
      expect(
        stableArtifactName(
          appName: 'my_app',
          key: 'android',
          mode: 'release',
          buildName: '1.2.3+45',
          buildNumber: '',
          extension: '.aab',
        ),
        'my_app-android-release-1.2.3_45.aab',
      );
      expect(
        stableArtifactName(
          appName: 'my_app',
          key: 'web',
          mode: 'release',
          buildName: '',
          buildNumber: '',
          extension: '',
        ),
        'my_app-web-release',
      );
      expect(
        () => stableArtifactName(
          appName: '../bad',
          key: 'linux',
          mode: 'release',
          buildName: '1.0.0',
          buildNumber: '1',
          extension: '',
        ),
        throwsA(isA<DistException>()),
      );
    },
  );

  test('fileExtension preserves compound tar suffixes and regular exts', () {
    expect(fileExtension('foo.tar.gz', isDirectory: false), '.tar.gz');
    expect(fileExtension('app-release.aab', isDirectory: false), '.aab');
    expect(fileExtension('bundle_dir.app', isDirectory: true), '');
  });

  test('resolveOutDirectory refuses workspace escape, ws root, and /', () {
    expect(
      () => resolveOutDirectory(
        '../outside',
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
      ),
      throwsA(isA<DistException>()),
    );
    expect(
      () => resolveOutDirectory(
        '.',
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
      ),
      throwsA(isA<DistException>()),
    );
    expect(
      () => resolveOutDirectory(
        workspace.path,
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
      ),
      throwsA(isA<DistException>()),
    );
    expect(
      () => resolveOutDirectory(
        '/',
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
      ),
      throwsA(isA<DistException>()),
    );
    expect(
      resolveOutDirectory(
        'dist/release',
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
      ),
      '${workspace.path}/dist/release',
    );

    final outsideDir = Directory('${tempRoot.path}/outside_target')
      ..createSync();
    Link('${workspace.path}/escape_link').createSync(outsideDir.path);
    expect(
      () => resolveOutDirectory(
        'escape_link/new_subdir',
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
      ),
      throwsA(isA<DistException>()),
    );
  });

  test(
    'copies directory (resolving symlinks, writable, +x), file, and symbols',
    () {
      final srcDir = Directory('${tempRoot.path}/src')..createSync();
      final realExe = File('${srcDir.path}/real_bin')
        ..writeAsStringSync('#!/bin/sh\necho ok\n');
      final realData = File('${srcDir.path}/real_data.json')
        ..writeAsStringSync('{"ok":true}\n');
      if (!Platform.isWindows) {
        Process.runSync('chmod', ['0555', realExe.path]);
        Process.runSync('chmod', ['0444', realData.path]);
      }

      final bundleDir = Directory('${srcDir.path}/linux_bundle')..createSync();
      Link('${bundleDir.path}/my_app').createSync(realExe.path);
      Directory('${bundleDir.path}/data').createSync();
      Link('${bundleDir.path}/data/info.json').createSync(realData.path);

      final aabFile = File('${srcDir.path}/app.aab')
        ..writeAsBytesSync([1, 2, 3, 4, 5]);
      final versionFile = File('${srcDir.path}/ver.json')
        ..writeAsStringSync('{"build_name":"1.2.3","build_number":"45"}');
      final symbolsZip = File('${srcDir.path}/symbols.zip')
        ..writeAsBytesSync([80, 75, 5, 6]);

      final configFile = File('${tempRoot.path}/config.json')
        ..writeAsStringSync(
          jsonEncode({
            'app_name': 'my_app',
            'artifacts': [
              {
                'key': 'linux',
                'platform': 'linux',
                'mode': 'release',
                'bundle': bundleDir.path,
                'is_directory': true,
                'build_name': null,
                'build_number': null,
                'version_file': versionFile.path,
              },
              {
                'key': 'android-prod',
                'platform': 'android',
                'mode': 'release',
                'bundle': aabFile.path,
                'is_directory': false,
                'build_name': '1.2.3',
                'build_number': '45',
                'version_file': null,
              },
              {
                'key': 'android-dev',
                'platform': 'android',
                'mode': 'release',
                'bundle': aabFile.path,
                'is_directory': false,
                'build_name': '1.2.3',
                'build_number': '45',
                'version_file': null,
              },
            ],
            'symbols': [symbolsZip.path],
            'skipped': ["'ios' (:app_ios: requires macos host)"],
          }),
        );

      final log = StringBuffer();
      final DistCliOptions opts = parseDistArgs([
        '--out',
        'dist',
        '--config',
        configFile.path,
      ]);
      final List<Map<String, Object?>> entries = runDist(
        opts,
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: log,
      );

      expect(log.toString(), contains("flutter_dist: skipped 'ios'"));
      expect(entries, hasLength(4));

      final distDir = '${workspace.path}/dist';
      final copiedExe = File('$distDir/my_app-linux-release-1.2.3_45/my_app');
      final copiedData = File(
        '$distDir/my_app-linux-release-1.2.3_45/data/info.json',
      );
      expect(copiedExe.existsSync(), isTrue);
      expect(copiedData.existsSync(), isTrue);
      expect(
        FileSystemEntity.isLinkSync(copiedExe.path),
        isFalse,
        reason: 'symlinks inside directory outputs must be resolved',
      );
      if (!Platform.isWindows) {
        final int exeMode = FileStat.statSync(copiedExe.path).mode;
        final int dataMode = FileStat.statSync(copiedData.path).mode;
        expect(exeMode & 0x49, isNonZero, reason: 'executable bit preserved');
        expect(exeMode & 0x80, isNonZero, reason: 'copied exe is writable');
        expect(dataMode & 0x80, isNonZero, reason: 'copied data is writable');
      }

      expect(
        File('$distDir/my_app-android-prod-release-1.2.3_45.aab').existsSync(),
        isTrue,
      );
      expect(
        File('$distDir/my_app-android-dev-release-1.2.3_45.aab').existsSync(),
        isTrue,
      );
      expect(
        File('$distDir/my_app-symbols-release-1.2.3_45.zip').existsSync(),
        isTrue,
      );

      final List<int> manifestBytes1 = File(
        '$distDir/manifest.json',
      ).readAsBytesSync();
      final String sums1 = File('$distDir/SHA256SUMS').readAsStringSync();
      final manifest =
          jsonDecode(utf8.decode(manifestBytes1)) as Map<String, Object?>;
      final List<Map<String, Object?>> artifacts =
          (manifest['artifacts']! as List<Object?>)
              .cast<Map<String, Object?>>();
      final Map<String, Object?> aabEntry = artifacts.firstWhere(
        (e) => e['key'] == 'android-prod',
      );
      expect(aabEntry['version'], '1.2.3+45');
      expect(aabEntry['size'], 5);
      expect(aabEntry['sha256'], sha256FileHex(aabFile));
      expect(
        sums1,
        contains(
          '${sha256FileHex(aabFile)}  my_app-android-prod-release-1.2.3_45.aab',
        ),
      );
      expect(
        sums1,
        contains(
          '${sha256FileHex(realExe)}  my_app-linux-release-1.2.3_45/my_app',
        ),
      );

      // Re-running on identical inputs produces byte-identical manifests.
      runDist(
        opts,
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: StringBuffer(),
      );
      expect(File('$distDir/manifest.json').readAsBytesSync(), manifestBytes1);
      expect(File('$distDir/SHA256SUMS').readAsStringSync(), sums1);
    },
  );

  test(
    '--add attaches external file and stale cleanup preserves unrelated files',
    () {
      final srcDir = Directory('${tempRoot.path}/src')..createSync();
      File('${workspace.path}/signed.aab').writeAsBytesSync([9, 8, 7]);
      final webDir1 = Directory('${srcDir.path}/web1')..createSync();
      File('${webDir1.path}/index.html').writeAsStringSync('<h1>v1</h1>');
      final webDir2 = Directory('${srcDir.path}/web2')..createSync();
      File('${webDir2.path}/index.html').writeAsStringSync('<h1>v2</h1>');

      final distDir = Directory('${workspace.path}/dist')..createSync();
      final userNote = File('${distDir.path}/keep_me.txt')
        ..writeAsStringSync('do not delete');
      final userFolder = Directory('${distDir.path}/keep_dir')..createSync();
      File('${userFolder.path}/item.txt').writeAsStringSync('keep');

      final config1 = File('${tempRoot.path}/c1.json')
        ..writeAsStringSync(
          jsonEncode({
            'app_name': 'my_app',
            'artifacts': [
              {
                'key': 'web',
                'platform': 'web',
                'mode': 'release',
                'bundle': webDir1.path,
                'is_directory': true,
                'build_name': '1.0.0',
                'build_number': '1',
                'version_file': null,
              },
            ],
            'symbols': <String>[],
            'skipped': <String>[],
          }),
        );

      runDist(
        parseDistArgs([
          '--out',
          'dist',
          '--config',
          config1.path,
          '--add',
          'android=signed.aab',
        ]),
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: StringBuffer(),
      );
      expect(
        Directory('${distDir.path}/my_app-web-release-1.0.0_1').existsSync(),
        isTrue,
      );
      expect(
        File('${distDir.path}/my_app-android-release-1.0.0_1.aab').existsSync(),
        isTrue,
      );

      // Run 2 drops --add android and bumps web version to 2.0.0+2.
      final config2 = File('${tempRoot.path}/c2.json')
        ..writeAsStringSync(
          jsonEncode({
            'app_name': 'my_app',
            'artifacts': [
              {
                'key': 'web',
                'platform': 'web',
                'mode': 'release',
                'bundle': webDir2.path,
                'is_directory': true,
                'build_name': '2.0.0',
                'build_number': '2',
                'version_file': null,
              },
            ],
            'symbols': <String>[],
            'skipped': <String>[],
          }),
        );
      runDist(
        parseDistArgs(['--out', 'dist', '--config', config2.path]),
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: StringBuffer(),
      );

      expect(
        Directory('${distDir.path}/my_app-web-release-1.0.0_1').existsSync(),
        isFalse,
        reason: 'previous dist web directory should be removed',
      );
      expect(
        File('${distDir.path}/my_app-android-release-1.0.0_1.aab').existsSync(),
        isFalse,
        reason: 'previous dist android file should be removed',
      );
      expect(
        Directory('${distDir.path}/my_app-web-release-2.0.0_2').existsSync(),
        isTrue,
      );
      expect(userNote.existsSync(), isTrue);
      expect(File('${userFolder.path}/item.txt').existsSync(), isTrue);
    },
  );

  test(
    'replaces an existing file with a directory output and protects manifest metadata',
    () {
      final srcDir = Directory('${tempRoot.path}/src_swap')..createSync();
      final webDir = Directory('${srcDir.path}/web')..createSync();
      File('${webDir.path}/index.html').writeAsStringSync('<h1>ok</h1>');

      final distDir = Directory('${workspace.path}/dist_swap')..createSync();
      // Plant a regular file at the exact target directory artifact path.
      File('${distDir.path}/my_app-web-release-1.0.0_1')
          .writeAsStringSync('stale file blocking directory swap');
      // Plant a corrupted manifest listing metadata files as managed paths.
      File('${distDir.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          'schema': 1,
          'app_name': 'my_app',
          'artifacts': [
            {'path': 'manifest.json'},
            {'path': 'SHA256SUMS'},
          ],
        }),
      );

      final configFile = File('${tempRoot.path}/swap_cfg.json')
        ..writeAsStringSync(
          jsonEncode({
            'app_name': 'my_app',
            'artifacts': [
              {
                'key': 'web',
                'platform': 'web',
                'mode': 'release',
                'bundle': webDir.path,
                'is_directory': true,
                'build_name': '1.0.0',
                'build_number': '1',
                'version_file': null,
              },
            ],
            'symbols': <String>[],
            'skipped': <String>[],
          }),
        );

      runDist(
        parseDistArgs(['--out', 'dist_swap', '--config', configFile.path]),
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: StringBuffer(),
      );

      expect(
        Directory('${distDir.path}/my_app-web-release-1.0.0_1').existsSync(),
        isTrue,
      );
      expect(
        File(
          '${distDir.path}/my_app-web-release-1.0.0_1/index.html',
        ).readAsStringSync(),
        '<h1>ok</h1>',
      );
      expect(File('${distDir.path}/manifest.json').existsSync(), isTrue);
      expect(File('${distDir.path}/SHA256SUMS').existsSync(), isTrue);
    },
  );
}
