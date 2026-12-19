/// Compares the extract lines of `docs/api.txt` with what the extracts in
/// `//docs:all_doc_extracts` give (`//docs:api_test`).
///
/// `bazel run //docs:api_test -- --write=PATH` writes the lines to PATH
/// instead; `python3 -I docs/public_api_test.py --update` at the repository
/// root calls it and writes the whole file.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'doc_check.dart';
import 'emit.dart';

const _update = 'python3 -I docs/public_api_test.py --update';
const _removedHeading =
    'In the file, gone from the code (a removal or change needs `!` in the '
    'commit title, unless the line is experimental or beta):';

String _env(String key) {
  final String? value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    throw StateError('$key is not set; //docs:api_test must pass it');
  }
  return value;
}

String _generated() {
  final runfiles = Runfiles.create();
  return emitApiText(
    readExtracts([
      for (final e in _env('DOC_CHECK_EXTRACTS_RLOCATIONS').split(' '))
        runfiles.rlocation(e),
    ]),
    repo: 'rules_flutter',
  );
}

void main(List<String> args) {
  final Iterable<String> write = args
      .where((a) => a.startsWith('--write='))
      .map((a) => a.substring('--write='.length));
  if (write.isNotEmpty) {
    // package:test fails a run that declares no test, so the write is one.
    test('writes the API lines to ${write.first}', () {
      File(write.first).writeAsStringSync(_generated());
    });
    return;
  }
  test('docs/api.txt lists the API the extracts give', () {
    final String apiText = File(
      Runfiles.create().rlocation(_env('API_TEXT_RLOCATION')),
    ).readAsStringSync();
    final ({List<String> removed, List<String> added}) diff = apiTextDiff(
      apiText,
      _generated(),
    );
    final List<String> removed = diff.removed;
    final List<String> added = diff.added;
    if (removed.isEmpty && added.isEmpty) return;
    fail(
      [
        'rules_flutter/docs/api.txt is not the API of the code.',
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
