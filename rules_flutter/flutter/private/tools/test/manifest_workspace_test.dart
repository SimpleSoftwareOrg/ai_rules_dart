import 'dart:io';

import 'package:test/test.dart';

import '../manifest_workspace.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('manifest_workspace.'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String file(String path, String text) {
    final file = File('${tmp.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    return file.path;
  }

  group('findRunfilesManifest', () {
    test('takes the one the environment names', () {
      final String manifest = file('MANIFEST', '');
      expect(
        findRunfilesManifest({'RUNFILES_MANIFEST_FILE': manifest}, 'none'),
        manifest,
      );
    });

    test('finds the one of a runfiles directory or beside the program', () {
      final String inside = file('a.runfiles/MANIFEST', '');
      expect(
        findRunfilesManifest({'RUNFILES_DIR': '${tmp.path}/a.runfiles'}, ''),
        inside,
      );
      expect(findRunfilesManifest(const {}, '${tmp.path}/a'), inside);
      final String beside = file('b.runfiles_manifest', '');
      expect(findRunfilesManifest(const {}, '${tmp.path}/b'), beside);
    });

    test('is null without one', () {
      expect(findRunfilesManifest(const {}, '${tmp.path}/a'), isNull);
    });
  });

  test('workspaceEntries keeps the workspace, without the exceptions', () {
    expect(
      workspaceEntries(
        [
          '_main/test/goldens/box.png C:/src/my app/box.png',
          '_main/big.dill C:/out/big.dill',
          'other+/data.txt C:/ext/data.txt',
          r' _main/two\swords.txt C:/src/two\swords.txt',
          '',
          '_main/without_a_target',
        ],
        '_main',
        except: {'_main/big.dill'},
      ),
      [
        (path: 'test/goldens/box.png', real: 'C:/src/my app/box.png'),
        (path: 'two words.txt', real: 'C:/src/two words.txt'),
      ],
    );
  });

  test('layOutEntries copies files, directories and what links name', () {
    final String golden = file('real/box.png', 'golden');
    file('real/tree/sub/nested.txt', 'nested');
    Link('${tmp.path}/real/link.txt').createSync(golden);
    Link('${tmp.path}/real/tree/link.txt').createSync(golden);
    final entries = <WorkspaceEntry>[
      (path: 'test/goldens/box.png', real: golden),
      (path: 'tree', real: '${tmp.path}/real/tree'),
      (path: 'linked.txt', real: '${tmp.path}/real/link.txt'),
      (path: 'missing.txt', real: '${tmp.path}/real/missing.txt'),
    ];
    final into = '${tmp.path}/into';
    expect(entriesInPlace(entries, into), isFalse);

    layOutEntries(entries, into);

    expect(entriesInPlace(entries, into), isTrue);
    for (final MapEntry(key: path, value: text) in {
      'test/goldens/box.png': 'golden',
      'tree/sub/nested.txt': 'nested',
      'tree/link.txt': 'golden',
      'linked.txt': 'golden',
    }.entries) {
      final copy = '$into/$path';
      expect(FileSystemEntity.isLinkSync(copy), isFalse, reason: path);
      expect(File(copy).readAsStringSync(), text, reason: path);
    }
  });
}
