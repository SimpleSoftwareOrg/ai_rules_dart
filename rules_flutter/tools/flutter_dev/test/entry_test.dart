// The stock tool's `--target`: the app's main relative to the project, in the path style of every
// host, whatever host runs the test.
import 'package:flutter_dev/flutter_dev.dart' show UsageException;
import 'package:flutter_dev/src/entry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  for (final (String style, p.Context c, String ws)
      in <(String, p.Context, String)>[
        (
          'Windows',
          p.Context(style: p.Style.windows, current: r'C:\'),
          r'C:\src\ws',
        ),
        ('POSIX', p.Context(style: p.Style.posix, current: '/'), '/src/ws'),
      ]) {
    group('$style paths', () {
      String? entry(String? main, {String? project, String? given}) =>
          entryPoint(
            main: main,
            label: '//:app',
            workspace: ws,
            projectDir: project ?? ws,
            given: given,
            context: c,
            realDirectory: (String d) => d,
          );

      test('the main, relative to the project, with /', () {
        expect(entry('lib/main_dev.dart'), 'lib/main_dev.dart');
        expect(
          entry('app/lib/main_dev.dart', project: c.join(ws, 'app')),
          'lib/main_dev.dart',
        );
        expect(entry(null), isNull);
      });

      test(
        "the user's --target naming the same file, relative or absolute",
        () {
          for (final given in <String>[
            'lib/main_dev.dart',
            './lib/../lib/main_dev.dart',
            c.join(ws, 'lib', 'main_dev.dart'),
            if (c.style == p.Style.windows) r'lib\main_dev.dart',
            if (c.style == p.Style.windows) r'C:\SRC\WS\lib\main_dev.dart',
          ]) {
            expect(
              entry('lib/main_dev.dart', given: given),
              'lib/main_dev.dart',
              reason: given,
            );
          }
        },
      );

      test('another file, or a main outside the project, is refused', () {
        expect(
          () => entry('lib/main_dev.dart', given: 'lib/main.dart'),
          throwsA(isA<UsageException>()),
        );
        expect(
          () => entry(
            'lib/main_dev.dart',
            given: c.join(c.dirname(ws), 'lib', 'main_dev.dart'),
          ),
          throwsA(isA<UsageException>()),
        );
        expect(
          () => entry('lib/main.dart', project: c.join(ws, 'app')),
          throwsA(isA<UsageException>()),
        );
        expect(
          () => entry('../other_repo/lib/main.dart'),
          throwsA(isA<UsageException>()),
        );
      });
    });
  }

  test('the -t and --target spellings', () {
    expect(targetOption(<String>['-d', 'x', '-t', 'a.dart']), 'a.dart');
    expect(targetOption(<String>['-ta.dart']), 'a.dart');
    expect(targetOption(<String>['-t=a.dart']), 'a.dart');
    expect(targetOption(<String>['--target', 'a.dart']), 'a.dart');
    expect(targetOption(<String>['--target=a.dart']), 'a.dart');
    expect(targetOption(<String>['--machine', '-d', 'linux']), isNull);
  });
}
