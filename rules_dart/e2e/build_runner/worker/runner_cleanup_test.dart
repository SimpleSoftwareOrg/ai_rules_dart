import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_dart_build_runner/runner.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('runner_cleanup_test');
  });

  tearDown(() {
    deleteDirectoryForTesting(tmp.path);
  });

  test('deleteDirectoryForTesting deletes 0555/0444 dirs without traversing symlinks', () {
    final outside = Directory(p.join(tmp.path, 'outside'))..createSync();
    final keep = File(p.join(outside.path, 'keep.txt'))
      ..writeAsStringSync('keep\n');

    final tree = Directory(p.join(tmp.path, 'tree'))..createSync();
    final nested = Directory(p.join(tree.path, 'ro_sub'))..createSync();
    final roFile = File(p.join(nested.path, 'locked.txt'))
      ..writeAsStringSync('locked\n');
    Link(p.join(tree.path, 'link_to_outside')).createSync(outside.path);

    if (Platform.isWindows) {
      Process.runSync('attrib', ['+R', roFile.path]);
      Process.runSync('attrib', ['+R', nested.path]);
      Process.runSync('attrib', ['+R', tree.path]);
    } else {
      Process.runSync('chmod', ['0444', roFile.path]);
      Process.runSync('chmod', ['0555', nested.path]);
      Process.runSync('chmod', ['0555', tree.path]);
    }

    deleteDirectoryForTesting(tree.path, renameFallback: false);
    expect(tree.existsSync(), isFalse);
    expect(keep.existsSync(), isTrue);
  });

  test('deleteEntityForTesting renames un-deletable directories using deterministic counter', () {
    if (Platform.isWindows) return;
    final parent = Directory(p.join(tmp.path, 'parent'))..createSync();
    for (var i = 0; i < 2; i++) {
      final stuckDir = Directory(p.join(parent.path, 'dir_$i'))..createSync();
      final child = File(p.join(stuckDir.path, 'child.txt'))
        ..writeAsStringSync('x\n');
      Process.runSync('chmod', ['0555', stuckDir.path]);
      addTearDown(() {
        for (final e in parent.listSync(followLinks: false)) {
          if (e is Directory) {
            Process.runSync('chmod', ['0755', e.path]);
          }
        }
      });

      // With clearReadOnly suppressed, deletion fails; renameFallback=false
      // rethrows without leaving .old artifacts, while renameFallback=true
      // renames the Directory aside using an incrementing suffix.
      expect(
        () => deleteEntityForTesting(
          stuckDir.path,
          renameFallback: false,
          clearReadOnly: (_, {required isDirectory}) {},
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(child.existsSync(), isTrue);

      deleteEntityForTesting(
        stuckDir.path,
        renameFallback: true,
        clearReadOnly: (_, {required isDirectory}) {},
      );
      expect(stuckDir.existsSync(), isFalse);
      final renamed = Directory(p.join(parent.path, 'dir_$i.$pid.$i.old'));
      expect(renamed.existsSync(), isTrue);
    }
  });
}
