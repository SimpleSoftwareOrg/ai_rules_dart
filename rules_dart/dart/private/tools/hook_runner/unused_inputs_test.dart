import 'package:test/test.dart';

import 'unused_inputs.dart';

void main() {
  test('a depfile names its files after the target, escapes undone', () {
    expect(
      depfileInputs('out.dill: /x/a.dart /x/with\\ space.dart c\\\\d.dart\n'),
      {'/x/a.dart', '/x/with space.dart', r'c\d.dart'},
    );
    expect(depfileInputs(''), isEmpty);
  });

  List<String> unused(
    List<String> used, {
    Map<String, String> links = const {},
  }) => unusedInputs(
    ['pkg/lib/a.dart', 'pkg/lib/src/b.dart'],
    used,
    '/exec',
    resolve: (path) => links[path] ?? path,
  );

  test('an input nothing read is unused', () {
    expect(unused(['/exec/pkg/lib/a.dart']), ['pkg/lib/src/b.dart']);
    expect(unused(['pkg/src/x.c']), ['pkg/lib/a.dart', 'pkg/lib/src/b.dart']);
  });

  test('an input under a directory that was read is used', () {
    expect(unused(['/exec/pkg/lib/src/']), ['pkg/lib/a.dart']);
    expect(unused(['/exec/pkg']), isEmpty);
  });

  test('an input read through the file it links to is used', () {
    expect(
      unused(
        ['/src/b.dart'],
        links: {'/exec/pkg/lib/src/b.dart': '/src/b.dart'},
      ),
      ['pkg/lib/a.dart'],
    );
  });

  test('where nothing is known to be read, no input is unused', () {
    expect(unused([]), isEmpty);
  });
}
