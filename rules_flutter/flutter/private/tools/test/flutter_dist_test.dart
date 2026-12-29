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
import '../user_path.dart';
import 'one_folder_disk.dart';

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
    final outside = Directory('${tempRoot.path}/outside')..createSync();
    Link('${workspace.path}/escape_link').createSync(outside.path);
    Link('${outside.path}/up').createSync(tempRoot.path);
    Directory('${workspace.path}/.git').createSync();
    Link('${workspace.path}/.git/kept').createSync(outside.path);
    Directory('${outside.path}/linked').createSync();
    Link('${outside.path}/linked/.git').createSync(tempRoot.path);
    Link('${outside.path}/top').createSync(
      Platform.isWindows ? tempRoot.path.substring(0, 3) : '/',
    );
    String resolve(String out, {String? from}) => resolveOutDirectory(
      out,
      workspaceRoot: from ?? workspace.path,
      workingDir: from ?? workspace.path,
    );
    for (final MapEntry(key: out, value: why) in {
      '../outside': 'escapes workspace root',
      '.': 'at or above workspace root',
      '..': 'at or above workspace root',
      workspace.path: 'at or above workspace root',
      '/': 'at filesystem root',
      'escape_link/new': 'resolving outside workspace root',
      '${outside.path}/up': 'at or above workspace root',
      '${outside.path}/top': 'at or above workspace root',
      '.git/hooks': 'in a .git directory',
      '${workspace.path}/.git': 'in a .git directory',
      // Never writes into a .git folder.
      '${outside.path}/.git/hooks': 'in a .git directory',
      '${outside.path}/new/.git': 'in a .git directory',
      '${outside.path}/linked/.git/new': 'in a .git directory',
      '${workspace.path}/.git/kept/new': 'in a .git directory',
    }.entries) {
      expect(
        () => resolve(out),
        throwsA(
          isA<DistException>().having((e) => e.message, out, contains(why)),
        ),
      );
    }
    // A worktree can lie in a .git folder itself.
    final worktree = Directory('${outside.path}/.git/wt/app')
      ..createSync(recursive: true);
    expect(
      resolve('dist', from: worktree.path),
      normalizePath('${worktree.path}/dist'),
    );
    expect(
      () => resolve('${outside.path}/.git/hooks', from: worktree.path),
      throwsA(isA<DistException>()),
    );
    final again = Directory('${tempRoot.path}/again/ws')
      ..createSync(recursive: true);
    // Compares folders, not texts.
    IOOverrides.runWithIOOverrides(
      () {
        for (final Directory folder in [again, again.parent]) {
          expect(
            () => resolve(folder.path),
            throwsA(
              isA<DistException>().having(
                (e) => e.message,
                folder.path,
                contains('at or above workspace root'),
              ),
            ),
          );
        }
        Link('${workspace.path}/again_link').createSync(again.path);
        expect(
          resolve('again_link/new'),
          normalizePath('${workspace.path}/again_link/new'),
        );
      },
      OneFolderDisk(
        normalizePath(tempRoot.resolveSymbolicLinksSync()),
        normalizePath(again.parent.resolveSymbolicLinksSync()),
      ),
    );
    // The top of a disk has the whole path of the workspace below it.
    final String ws = normalizePath(workspace.resolveSymbolicLinksSync());
    final String below = normalizePath(
      '${outside.resolveSymbolicLinksSync()}/disk/'
      '${ws.replaceFirst(RegExp('^[A-Za-z]:'), '')}',
    );
    Directory(below).createSync(recursive: true);
    IOOverrides.runWithIOOverrides(
      () => expect(
        () => resolve('${outside.path}/disk'),
        throwsA(isA<DistException>()),
      ),
      OneFolderDisk(ws, below),
    );
    expect(
      resolve('dist/release'),
      normalizePath('${workspace.path}/dist/release'),
    );
    expect(
      resolve('${outside.path}/new'),
      normalizePath('${outside.path}/new'),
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

  test('reads only its own manifest, and says where it wrote', () {
    final bundle = File('${tempRoot.path}/app.aab')..writeAsBytesSync([1]);
    final config = File('${tempRoot.path}/own_cfg.json')
      ..writeAsStringSync(
        jsonEncode({
          'app_name': 'my_app',
          'artifacts': [
            {
              'key': 'android',
              'platform': 'android',
              'mode': 'release',
              'bundle': bundle.path,
              'is_directory': false,
            },
          ],
        }),
      );
    final distDir = Directory('${workspace.path}/dist')..createSync();
    final old = Directory('${distDir.path}/old');
    final odd = Directory('${distDir.path}/odd.');
    String run(Map<String, Object?> manifest) {
      for (final folder in [old, if (!Platform.isWindows) odd]) {
        folder.createSync();
        File('${folder.path}/file').writeAsStringSync('content');
      }
      File('${distDir.path}/manifest.json').writeAsStringSync(
        jsonEncode({
          ...manifest,
          'artifacts': [
            for (final name in ['old', 'odd.', '.. ', '...', 'a/b', '..'])
              {'path': name},
          ],
        }),
      );
      final log = StringBuffer();
      runDist(
        parseDistArgs(['--out', 'dist', '--config', config.path]),
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: log,
      );
      expect(
        File('${distDir.path}/my_app-android-release.aab').existsSync(),
        isTrue,
      );
      expect(odd.existsSync(), !Platform.isWindows);
      return '$log';
    }

    for (final Map<String, Object?> other in [
      {},
      {'schema': 1},
      {'app_name': 'my_app'},
      {'schema': 1, 'app_name': 'other_app'},
      {'schema': 2, 'app_name': 'my_app'},
    ]) {
      run(other);
      expect(old.existsSync(), isTrue, reason: '$other');
    }
    expect(
      run({'schema': 1, 'app_name': 'my_app'}),
      endsWith(
        'flutter_dist: written to ${normalizePath(distDir.path)}\n',
      ),
    );
    expect(old.existsSync(), isFalse);
  });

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

  test(
    'file output replaces existing directory or symlink without touching target',
    () {
      final srcDir = Directory('${tempRoot.path}/src_file_swap')..createSync();
      final aabFile = File('${srcDir.path}/app.aab')
        ..writeAsBytesSync([1, 2, 3]);
      final outsideDir = Directory('${tempRoot.path}/outside_dir')
        ..createSync();
      final sentinel = File('${outsideDir.path}/keep.txt')
        ..writeAsStringSync('intact');

      final distDir = Directory('${workspace.path}/dist_file_swap')
        ..createSync();
      Directory('${distDir.path}/my_app-android-release-1.0.0_1.aab')
          .createSync();
      File('${distDir.path}/my_app-android-release-1.0.0_1.aab/old.txt')
          .writeAsStringSync('old');
      Link('${distDir.path}/my_app-android-link-release-1.0.0_1.aab')
          .createSync(outsideDir.path);

      final configFile = File('${tempRoot.path}/file_swap_cfg.json')
        ..writeAsStringSync(
          jsonEncode({
            'app_name': 'my_app',
            'artifacts': [
              {
                'key': 'android',
                'platform': 'android',
                'mode': 'release',
                'bundle': aabFile.path,
                'is_directory': false,
                'build_name': '1.0.0',
                'build_number': '1',
                'version_file': null,
              },
              {
                'key': 'android-link',
                'platform': 'android',
                'mode': 'release',
                'bundle': aabFile.path,
                'is_directory': false,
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
        parseDistArgs(['--out', 'dist_file_swap', '--config', configFile.path]),
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: StringBuffer(),
      );

      final replacedDir = File(
        '${distDir.path}/my_app-android-release-1.0.0_1.aab',
      );
      final replacedLink = File(
        '${distDir.path}/my_app-android-link-release-1.0.0_1.aab',
      );
      expect(replacedDir.readAsBytesSync(), [1, 2, 3]);
      expect(FileSystemEntity.isLinkSync(replacedLink.path), isFalse);
      expect(replacedLink.readAsBytesSync(), [1, 2, 3]);
      expect(sentinel.readAsStringSync(), 'intact');
    },
  );

  test(
    'supports multi-entry symbols with directories and Apple version_file keys',
    () {
      final srcDir = Directory('${tempRoot.path}/src_apple')..createSync();
      final ipaFile = File('${srcDir.path}/app.ipa')
        ..writeAsBytesSync([4, 5, 6]);
      final symFile = File('${srcDir.path}/app.symbols')
        ..writeAsStringSync('sym');
      final dsymDir = Directory('${srcDir.path}/App.app.dSYM/Contents')
        ..createSync(recursive: true);
      File('${dsymDir.path}/Info.plist').writeAsStringSync('<plist/>');
      final appleVersionFile = File('${srcDir.path}/apple_ver.json')
        ..writeAsStringSync(
          '{"short_version_string":"3.2.1","build_version":"9"}',
        );

      final configFile = File('${tempRoot.path}/apple_cfg.json')
        ..writeAsStringSync(
          jsonEncode({
            'app_name': 'my_app',
            'artifacts': [
              {
                'key': 'ios',
                'platform': 'ios',
                'mode': 'release',
                'bundle': ipaFile.path,
                'is_directory': false,
                'build_name': null,
                'build_number': null,
                'version_file': appleVersionFile.path,
              },
            ],
            'symbols': [symFile.path, '${srcDir.path}/App.app.dSYM'],
            'skipped': <String>[],
          }),
        );

      runDist(
        parseDistArgs(['--out', 'dist_apple', '--config', configFile.path]),
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: StringBuffer(),
      );

      final distDir = '${workspace.path}/dist_apple';
      expect(
        File('$distDir/my_app-ios-release-3.2.1_9.ipa').existsSync(),
        isTrue,
      );
      expect(
        File('$distDir/my_app-symbols-release-3.2.1_9/app.symbols')
            .existsSync(),
        isTrue,
      );
      expect(
        File(
          '$distDir/my_app-symbols-release-3.2.1_9/App.app.dSYM/Contents/Info.plist',
        ).readAsStringSync(),
        '<plist/>',
      );
    },
  );

  test('a refused output is not copied, unless --add replaces it', () {
    final Directory root = Directory.systemTemp.createTempSync('dist_refused_');
    addTearDown(() => root.deleteSync(recursive: true));
    final app = File('${root.path}/app.zip')..writeAsStringSync('debug');
    final other = File('${root.path}/signed.zip')..writeAsStringSync('signed');
    final config = File('${root.path}/config.json')
      ..writeAsStringSync(
        jsonEncode({
          'app_name': 'my_app',
          'artifacts': [
            {
              'key': 'web',
              'platform': 'web',
              'mode': 'debug',
              'refusal': '//:app is a debug build',
              'bundle': app.path,
              'is_directory': false,
              'build_name': '1.0.0',
              'build_number': '1',
              'version_file': null,
            },
          ],
        }),
      );
    List<Map<String, Object?>> run(List<String> extra) => runDist(
      parseDistArgs(['--out', 'dist', '--config', config.path, ...extra]),
      workspaceRoot: root.path,
      workingDir: root.path,
      outSink: StringBuffer(),
    );
    expect(
      () => run(const []),
      throwsA(
        isA<DistException>().having(
          (e) => '$e',
          'text',
          contains('//:app is a debug build'),
        ),
      ),
    );
    expect(Directory('${root.path}/dist').existsSync(), isFalse);
    expect(run(['--add', 'web=${other.path}']), hasLength(1));
  });

  test('fails when symbols attribute conflicts with an output key', () {
    final srcDir = Directory('${tempRoot.path}/src_conflict')..createSync();
    final symFile = File('${srcDir.path}/app.symbols')..writeAsStringSync('s');
    final configFile = File('${tempRoot.path}/conflict_cfg.json')
      ..writeAsStringSync(
        jsonEncode({
          'app_name': 'my_app',
          'artifacts': [
            {
              'key': 'symbols',
              'platform': 'symbols',
              'mode': 'release',
              'bundle': symFile.path,
              'is_directory': false,
              'build_name': '1.0.0',
              'build_number': '1',
              'version_file': null,
            },
          ],
          'symbols': [symFile.path],
          'skipped': <String>[],
        }),
      );

    expect(
      () => runDist(
        parseDistArgs(['--out', 'dist_conflict', '--config', configFile.path]),
        workspaceRoot: workspace.path,
        workingDir: workspace.path,
        outSink: StringBuffer(),
      ),
      throwsA(isA<DistException>()),
    );
  });
}
