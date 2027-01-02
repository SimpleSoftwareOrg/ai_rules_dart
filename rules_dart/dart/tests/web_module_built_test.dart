// What the web modules of a small program hold, as the build writes them.
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final List<String> modules = [
    for (final String path in args.expand((arg) => arg.split(' ')))
      runfiles.rlocation(path),
  ];

  List<Map<String, dynamic>> filesOf(String module) =>
      ((jsonDecode(File('$module/index.json').readAsStringSync())
                  as Map<String, dynamic>)['files']
              as List)
          .cast<Map<String, dynamic>>();

  test('each library comes after what it imports, and the entry last', () {
    final defined = <String>[];
    for (final module in modules) {
      for (final Map<String, dynamic> file in filesOf(module)) {
        expect(defined, containsAll(file['imports'] as List));
        defined.addAll((file['libraries'] as List).cast<String>());
        final String text = File('$module/${file['path']}').readAsStringSync();
        for (final library in file['libraries'] as List) {
          expect(text, contains('dartDevEmbedder.defineLibrary("$library"'));
        }
        expect(File('$module/${file['path']}.map').existsSync(), isTrue);
      }
    }
    expect(defined, [
      'package:web_base/base.dart',
      'package:web_greeter/greeter.dart',
      'org-dartlang-root:///dart/tests/web_module_fixture/main.dart',
    ]);
  });
}
