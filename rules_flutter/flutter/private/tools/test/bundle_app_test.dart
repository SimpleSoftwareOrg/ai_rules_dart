import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

// Called in-process rather than spawned. Spawning meant `dart` from PATH and a
// hand-rolled search for the script — neither of which survives a Bazel test
// sandbox, where there is no PATH Dart and the source sits at its runfiles
// path. `main` only calls `exit` on a usage error, which no test here triggers,
// so it is safe to await directly; every other failure surfaces as a thrown
// exception the test can assert on.
import '../bundle_app.dart' as bundle_app;
import '../chmod.dart' as chmodlib;

void main() {
  group('bundle_app', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('bundle_app_test_');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    String configPath(Map<String, dynamic> config) {
      final f = File('${tempDir.path}/config.json');
      f.writeAsStringSync(json.encode(config));
      return f.path;
    }

    Future<void> run(Map<String, dynamic> config) =>
        bundle_app.main(['--config', configPath(config)]);

    test('copies files to correct destinations', () async {
      final srcFile = File('${tempDir.path}/source.txt')
        ..writeAsStringSync('hello');
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'copies': [
          {'src': srcFile.path, 'dst': 'data/source.txt'},
        ],
      });

      expect(File('$outputDir/data/source.txt').readAsStringSync(), 'hello');
    });

    test('creates nested output directories', () async {
      final srcFile = File('${tempDir.path}/src.txt')
        ..writeAsStringSync('nested');
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'copies': [
          {'src': srcFile.path, 'dst': 'a/b/c/deep.txt'},
        ],
      });

      expect(File('$outputDir/a/b/c/deep.txt').readAsStringSync(), 'nested');
    });

    test('copies directories recursively', () async {
      final srcDir = Directory('${tempDir.path}/srcdir')..createSync();
      File('${srcDir.path}/file1.txt').writeAsStringSync('one');
      final subDir = Directory('${srcDir.path}/sub')..createSync();
      File('${subDir.path}/file2.txt').writeAsStringSync('two');
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'copy_dirs': [
          {'src': srcDir.path, 'dst': 'copied'},
        ],
      });

      expect(File('$outputDir/copied/file1.txt').readAsStringSync(), 'one');
      expect(File('$outputDir/copied/sub/file2.txt').readAsStringSync(), 'two');
    });

    test('copies the file behind a link, named or in a directory', () async {
      final srcFile = File('${tempDir.path}/source.txt')
        ..writeAsStringSync('hello');
      Link('${tempDir.path}/link.txt').createSync(srcFile.path);
      Directory('${tempDir.path}/tree').createSync();
      Link('${tempDir.path}/tree/link.txt').createSync(srcFile.path);
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'copies': [
          {'src': '${tempDir.path}/link.txt', 'dst': 'link.txt'},
        ],
        'copy_dirs': [
          {'src': '${tempDir.path}/tree', 'dst': 'tree'},
        ],
      });

      for (final path in ['link.txt', 'tree/link.txt']) {
        final copy = '$outputDir/$path';
        expect(FileSystemEntity.isLinkSync(copy), isFalse, reason: path);
        expect(File(copy).readAsStringSync(), 'hello', reason: path);
      }
    });

    test('excludes by exact name and by extension, and only those', () async {
      final srcDir = Directory('${tempDir.path}/srcdir')..createSync();
      File('${srcDir.path}/main.dart.js').writeAsStringSync('js');
      File('${srcDir.path}/main.dart.js.deps').writeAsStringSync('deps');
      File('${srcDir.path}/main.dart.js.info.json').writeAsStringSync('info');
      File('${srcDir.path}/keep.me').writeAsStringSync('keep');
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'copy_dirs': [
          {
            'src': srcDir.path,
            'dst': '.',
            'exclude': ['*.deps', 'main.dart.js.info.json'],
          },
        ],
      });

      expect(File('$outputDir/main.dart.js').existsSync(), isTrue);
      expect(File('$outputDir/keep.me').existsSync(), isTrue);
      expect(File('$outputDir/main.dart.js.deps').existsSync(), isFalse);
      expect(File('$outputDir/main.dart.js.info.json').existsSync(), isFalse);
    });

    test('copies everything when no exclude is given', () async {
      // Nothing is filtered unless the build asked for it, so an asset
      // legitimately named `*.deps` survives.
      final srcDir = Directory('${tempDir.path}/srcdir')..createSync();
      File('${srcDir.path}/asset.deps').writeAsStringSync('mine');
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'copy_dirs': [
          {'src': srcDir.path, 'dst': '.'},
        ],
      });

      expect(File('$outputDir/asset.deps').readAsStringSync(), 'mine');
    });

    // Both shapes, because the validation has two branches and the
    // `*.`-prefixed one is the branch that can skip the check by taking the
    // extension path first — `*.info.*` looks like a valid extension pattern
    // right up to its second wildcard.
    for (final pattern in ['main.*.js', '*.info.*', '*.f?o', 'a?.txt']) {
      test('refuses `$pattern`, which would silently never match', () async {
        final srcDir = Directory('${tempDir.path}/srcdir')..createSync();
        File('${srcDir.path}/a.txt').writeAsStringSync('a');

        await expectLater(
          run({
            'output_dir': '${tempDir.path}/output',
            'copy_dirs': [
              {
                'src': srcDir.path,
                'dst': '.',
                'exclude': [pattern],
              },
            ],
          }),
          throwsA(isA<ArgumentError>()),
        );
      });
    }

    test('extracts a file out of a copied tree to a declared path', () async {
      final srcDir = Directory('${tempDir.path}/srcdir')..createSync();
      File('${srcDir.path}/main.dart.js.info.json').writeAsStringSync('{}');
      final declared = '${tempDir.path}/declared/app_info.json';

      await run({
        'output_dir': '${tempDir.path}/output',
        'extracts': [
          {'src': '${srcDir.path}/main.dart.js.info.json', 'dst': declared},
        ],
      });

      expect(File(declared).readAsStringSync(), '{}');
    });

    test('names the missing file when an extract source is absent', () async {
      await expectLater(
        run({
          'output_dir': '${tempDir.path}/output',
          'extracts': [
            {
              'src': '${tempDir.path}/gone.json',
              'dst': '${tempDir.path}/o.json',
            },
          ],
        }),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.path,
            'path',
            contains('gone.json'),
          ),
        ),
      );
    });

    test('creates symlinks', () async {
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'write_files': [
          {'path': 'target.txt', 'content': 'target content'},
        ],
        'symlinks': [
          {'target': 'target.txt', 'link': 'link.txt'},
        ],
      });

      expect(Link('$outputDir/link.txt').existsSync(), isTrue);
    }, testOn: '!windows');

    test('writes files with content', () async {
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'write_files': [
          {'path': 'info.txt', 'content': 'generated content'},
        ],
      });

      expect(
        File('$outputDir/info.txt').readAsStringSync(),
        'generated content',
      );
    });

    test('writes executable files with executable mode bits set', () async {
      final outputDir = '${tempDir.path}/output';

      await run({
        'output_dir': outputDir,
        'write_files': [
          {
            'path': 'MacOS/Runner',
            'content': '#!/bin/sh\nexit 0\n',
            'executable': true,
          },
        ],
      });

      final file = File('$outputDir/MacOS/Runner');
      expect(file.existsSync(), isTrue);
      final int mode = file.statSync().mode;
      expect(mode & 0x1ff, equals(0x1ed));
    }, testOn: '!windows');

    test(
      'preserves and sets executable bits on copies and copy_dirs',
      () async {
        final execSrc = File('${tempDir.path}/exec_src')
          ..writeAsStringSync('#!/bin/sh\nexit 0\n');
        chmodlib.chmodFile(execSrc.path, 0x1ed);

        final plainSrc = File('${tempDir.path}/plain_src')
          ..writeAsStringSync('plain');
        final forcedExecSrc = File('${tempDir.path}/forced_exec')
          ..writeAsStringSync('#!/bin/sh\nexit 0\n');

        final srcDir = Directory('${tempDir.path}/dir')..createSync();
        final subDir = Directory('${srcDir.path}/sub')..createSync();
        final dirTool = File('${subDir.path}/tool')
          ..writeAsStringSync('#!/bin/sh\nexit 0\n');
        chmodlib.chmodFile(dirTool.path, 0x16d); // 0555
        File('${subDir.path}/readme.txt').writeAsStringSync('hi');

        final outputDir = '${tempDir.path}/output';
        await run({
          'output_dir': outputDir,
          'copies': [
            {'src': execSrc.path, 'dst': 'bin/exec_src'},
            {'src': plainSrc.path, 'dst': 'data/plain_src'},
            {
              'src': forcedExecSrc.path,
              'dst': 'bin/forced_exec',
              'executable': true,
            },
          ],
          'copy_dirs': [
            {'src': srcDir.path, 'dst': 'extras'},
          ],
        });

        expect(
          File('$outputDir/bin/exec_src').statSync().mode & 0x1ff,
          equals(0x1ed),
        );
        expect(
          File('$outputDir/bin/forced_exec').statSync().mode & 0x1ff,
          equals(0x1ed),
        );
        expect(
          File('$outputDir/data/plain_src').statSync().mode & 0x49,
          equals(0),
        );
        expect(
          File('$outputDir/extras/sub/tool').statSync().mode & 0x1ff,
          equals(0x1ed),
        );
        expect(
          File('$outputDir/extras/sub/readme.txt').statSync().mode & 0x49,
          equals(0),
        );
      },
      testOn: '!windows',
    );

    test(
      'fails with conflict message naming path and both labels for copy vs copy_dir',
      () async {
        final existing = File('${tempDir.path}/libapp.so')
          ..writeAsStringSync('app');
        final extraDir = Directory('${tempDir.path}/extra')..createSync();
        File('${extraDir.path}/libapp.so').writeAsStringSync('collide');

        await expectLater(
          run({
            'output_dir': '${tempDir.path}/output',
            'copies': [
              {'src': existing.path, 'dst': 'lib/libapp.so'},
            ],
            'labels': {'lib/libapp.so': '//pkg:my_app'},
            'copy_dirs': [
              {
                'src': extraDir.path,
                'dst': 'lib',
                'label': '//pkg:extra_dir',
              },
            ],
          }),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('lib/libapp.so'),
                contains('//pkg:my_app'),
                contains('//pkg:extra_dir'),
              ),
            ),
          ),
        );
      },
    );

    test('fails when two copy_dirs write the same relative path', () async {
      final dirA = Directory('${tempDir.path}/dir_a/sub')
        ..createSync(recursive: true);
      File('${dirA.path}/dup.txt').writeAsStringSync('a');
      final dirB = Directory('${tempDir.path}/dir_b/sub')
        ..createSync(recursive: true);
      File('${dirB.path}/dup.txt').writeAsStringSync('b');

      await expectLater(
        run({
          'output_dir': '${tempDir.path}/output',
          'copy_dirs': [
            {
              'src': '${tempDir.path}/dir_a',
              'dst': '.',
              'label': '//pkg:dir_a',
            },
            {
              'src': '${tempDir.path}/dir_b',
              'dst': '.',
              'label': '//pkg:dir_b',
            },
          ],
        }),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('sub/dup.txt'),
              contains('//pkg:dir_a'),
              contains('//pkg:dir_b'),
            ),
          ),
        ),
      );
    });

    test('enforces case-insensitive conflict check when requested', () async {
      final lic = File('${tempDir.path}/LICENSE')..writeAsStringSync('a');
      final dir = Directory('${tempDir.path}/dir')..createSync();
      File('${dir.path}/license').writeAsStringSync('b');

      await expectLater(
        run({
          'output_dir': '${tempDir.path}/output',
          'case_insensitive': true,
          'copies': [
            {'src': lic.path, 'dst': 'data/LICENSE'},
          ],
          'labels': {'data/LICENSE': '//pkg:lic_upper'},
          'copy_dirs': [
            {'src': dir.path, 'dst': 'data', 'label': '//pkg:lic_dir'},
          ],
        }),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('data/license'),
              contains('//pkg:lic_upper'),
              contains('//pkg:lic_dir'),
            ),
          ),
        ),
      );
    });

    test('fails on a missing config file', () async {
      await expectLater(
        bundle_app.main(['--config', '${tempDir.path}/nonexistent.json']),
        throwsA(isA<FileSystemException>()),
      );
    });
  });
}
