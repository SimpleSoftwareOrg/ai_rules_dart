import 'dart:io';

import 'package:test/test.dart';

import 'patch_sources.dart';

String _lines(Iterable<Object> lines) => lines.map((l) => '$l\n').join();

const _patch = '''
diff --git a/pkg/a/lib/a.dart b/pkg/a/lib/a.dart
--- a/pkg/a/lib/a.dart\t2027-01-01 00:00:00
+++ b/pkg/a/lib/a.dart\t2027-01-02 00:00:00
@@ -2,3 +2,4 @@ void main() {
 two
-three
+THREE
+and more
 four
@@ -7,2 +8,1 @@
 seven
-eight
''';

const _original = [
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
];

const _patched = [
  'one',
  'two',
  'THREE',
  'and more',
  'four',
  'five',
  'six',
  'seven',
  'nine',
];

String _apply(List<String> lines, [String patch = _patch]) =>
    applyHunks(_lines(lines), parsePatch(patch).single.hunks);

Matcher _refuses(List<String> parts) => throwsA(
  isA<PatchException>().having(
    (e) => e.message,
    'message',
    allOf([for (final part in parts) contains(part)]),
  ),
);

void main() {
  test('applies each hunk of a file', () {
    expect(parsePatch(_patch).single.path, 'pkg/a/lib/a.dart');
    expect(_apply(_original), _lines(_patched));
  });

  test('reads a patch with the line ends of Windows', () {
    expect(
      _apply(_original, _patch.replaceAll('\n', '\r\n')),
      _lines(_patched),
    );
  });

  test('reads an empty line of context without its space', () {
    const patch = '''
--- a/a
+++ b/a
@@ -1,3 +1,3 @@
 one

-two
+TWO
''';
    expect(_apply(['one', '', 'two'], patch), _lines(['one', '', 'TWO']));
  });

  test('reads the lines of git between two files', () {
    const git =
        'diff --git a/x b/x\nindex 1234567..89abcde 100644\n'
        '--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n';
    expect(
      parsePatch('$git\n${git.replaceAll('/x', '/y')}').map((f) => f.path),
      ['x', 'y'],
    );
  });

  test('finds a hunk that has moved', () {
    expect(
      _apply(['new', 'new', ..._original]),
      _lines(['new', 'new', ..._patched]),
    );
  });

  test('refuses a hunk that has moved and fits twice', () {
    expect(
      () => _apply(['new', ..._original, 'two', 'three', 'four']),
      _refuses(['@@ -2,3 +2,4 @@', 'fits at the lines 3, 11']),
    );
  });

  test('refuses a hunk whose lines are different', () {
    expect(
      () => _apply([..._original.take(7), '8', 'nine']),
      _refuses(['@@ -7,2 +8,1 @@', 'are different']),
    );
  });

  test('refuses what it does not read', () {
    void refuses(String patch, String reason) =>
        expect(() => parsePatch(patch), _refuses([reason]), reason: patch);
    const head = '--- a/x\n+++ b/x\n';
    refuses('', 'changes no file');
    refuses('--- a/x\n+++ b/x\n', 'no hunk for x');
    refuses('--- a/x\n+++ b/y\n@@ -1 +1 @@\n-a\n+b\n', 'renames x');
    refuses('--- /dev/null\n+++ b/y\n@@ -0,0 +1 @@\n+b\n', 'names no file');
    refuses('--- a/../x\n+++ b/../x\n@@ -1 +1 @@\n-a\n+b\n', 'names no file');
    refuses('$head@@ -1,2 +1,2 @@\n-a\n+b\n', 'ends too early');
    refuses('$head@@ -1 +1,2 @@\n-a\n-b\n+c\n+d\n', 'wrong length');
    refuses('$head@@ -1 +1 @@\n-a\n+b\n c\n', 'too long');
    refuses('$head@@ -1,0 +1 @@\n+b\n', 'no context');
    refuses('$head@@ what @@\n', 'no hunk header');
    refuses('@@ -1 +1 @@\n-a\n+b\n', 'Line 1 belongs to no hunk');
    // What follows the lines that a hunk counts, behind an empty line.
    const whole = '$head@@ -1 +1 @@\n-a\n+b\n';
    refuses('$whole\n+c\n', 'Line 7 belongs to no hunk: +c');
    refuses('$whole\n c\n-d\n', 'Line 7 belongs to no hunk:  c');
    refuses('$whole\n@@ -3 +3 @@\n-c\n+d\n', 'Line 7 belongs to no hunk: @@');
    // Sections of git that name no line of a file.
    const git = '${whole}diff --git a/y b/y\n';
    refuses('${git}new file mode 100644\nindex 000..e69\n', 'new file mode');
    refuses('${git}deleted file mode 100644\nindex e69..000\n', 'deleted');
    refuses('${git}old mode 100644\nnew mode 100755\n', 'old mode');
    refuses(
      '${git}similarity index 100%\nrename from y\nrename to z\n',
      'similarity index',
    );
    refuses('${git}Binary files a/y and b/y differ\n', 'Binary files');
    refuses(
      '$head@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+b\n',
      'ends too early',
    );
  });

  group('the files', () {
    late Directory tmp;
    String file(String path, String text) {
      final file = File('${tmp.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
      return file.path;
    }

    void write(List<String> patches, [Map<String, String> added = const {}]) =>
        writePatchedSources(
          version: '3.13.7',
          source: '${tmp.path}/sdk',
          output: '${tmp.path}/out',
          patches: patches,
          additions: added,
        );

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('patch_sources_test.');
      file('sdk/pkg/a/lib/a.dart', _lines(_original));
      file('sdk/pkg/a/lib/b.dart', 'left alone');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('are those of the patches and the added ones, and no others', () {
      write(
        [
          file('1.patch', _patch),
          file(
            '2.patch',
            '--- a/pkg/a/lib/a.dart\n+++ b/pkg/a/lib/a.dart\n'
                '@@ -3 +3 @@\n-THREE\n+3\n',
          ),
        ],
        {'pkg/b/lib/c.dart': file('c.dart', 'added')},
      );
      final written = <String, String>{
        for (final File f in Directory(
          '${tmp.path}/out',
        ).listSync(recursive: true).whereType<File>())
          f.path.substring('${tmp.path}/out/'.length).replaceAll(r'\', '/'): f
              .readAsStringSync(),
      };
      expect(written, {
        'pkg/a/lib/a.dart': _lines(_patched).replaceFirst('THREE', '3'),
        'pkg/b/lib/c.dart': 'added',
      });
      expect(
        File('${tmp.path}/sdk/pkg/a/lib/a.dart').readAsStringSync(),
        _lines(_original),
      );
    });

    test('of a patch that does not apply are named, with the version', () {
      file('sdk/pkg/a/lib/a.dart', 'other\n');
      expect(
        () => write([file('front_end.patch', _patch)]),
        _refuses([
          'Dart 3.13.7',
          'front_end.patch',
          'pkg/a/lib/a.dart',
          '@@ -2,3 +2,4 @@',
        ]),
      );
      expect(Directory('${tmp.path}/out').existsSync(), isFalse);
    });

    test('that the SDK no longer has are named, with the version', () {
      File('${tmp.path}/sdk/pkg/a/lib/a.dart').deleteSync();
      expect(
        () => write([file('1.patch', _patch)]),
        _refuses(['Dart 3.13.7', 'There is no pkg/a/lib/a.dart']),
      );
    });

    test('that the rules replace are not patched', () {
      expect(
        () => write(
          [file('1.patch', _patch)],
          {'pkg/a/lib/a.dart': file('c.dart', 'replaced')},
        ),
        _refuses(['Dart 3.13.7', 'replace pkg/a/lib/a.dart']),
      );
    });
  });
}
