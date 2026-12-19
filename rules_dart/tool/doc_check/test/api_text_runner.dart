/// Compares the extract lines of `docs/api.txt` with what the extracts give
/// (`//docs:api_test`, which passes their runfiles paths as arguments).
///
/// `bazel run //docs:api_test -- --write=PATH` writes the lines to PATH
/// instead; `python3 -I docs/public_api_test.py --update` at the repository
/// root calls it and writes the whole file.
library;

import 'dart:io';

import 'package:doc_check/checker.dart';
import 'package:doc_check/emit.dart';
import 'package:doc_check/runfiles_paths.dart';
import 'package:test/test.dart';

const _update = 'python3 -I docs/public_api_test.py --update';
const _removedHeading =
    'In the file, gone from the code (a removal or change needs `!` in the '
    'commit title, unless the line is experimental or beta):';

String _required(String path) {
  final String? located = locateRunfile(path);
  if (located == null) throw StateError('missing input: $path');
  return located;
}

void main(List<String> args) {
  final List<String> extracts = [
    for (final a in args)
      if (!a.startsWith('--')) a,
  ];
  String generated() => emitApiText(
    decodeExtracts([
      for (final e in extracts) File(_required(e)).readAsBytesSync(),
    ]),
    repo: 'rules_dart',
  );
  final Iterable<String> write = args
      .where((a) => a.startsWith('--write='))
      .map((a) => a.substring('--write='.length));
  if (write.isNotEmpty) {
    // package:test fails a run that declares no test, so the write is one.
    test('writes the API lines to ${write.first}', () {
      File(write.first).writeAsStringSync(generated());
    });
    return;
  }
  test('docs/api.txt lists the API the extracts give', () {
    expect(extracts, isNotEmpty, reason: 'no extracts were passed');
    final String apiText = File(_required('_main/docs/api.txt'))
        .readAsStringSync();
    final ({List<String> removed, List<String> added}) diff = apiTextDiff(
      apiText,
      generated(),
    );
    final List<String> removed = diff.removed;
    final List<String> added = diff.added;
    if (removed.isEmpty && added.isEmpty) return;
    fail(
      [
        'rules_dart/docs/api.txt is not the API of the code.',
        if (removed.isNotEmpty) ...[
          _removedHeading,
          for (final l in removed) '  - $l',
        ],
        if (added.isNotEmpty) ...[
          'In the code, not in the file yet:',
          for (final l in added) '  + $l',
        ],
        'Write it again with `$_update` at the repository root, and commit it.',
      ].join('\n'),
    );
  });
}
