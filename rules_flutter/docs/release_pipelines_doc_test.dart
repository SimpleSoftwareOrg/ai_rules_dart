/// Verifies that every fenced snippet in `release-pipelines.md` equals the file
/// named on the line above it under `snippets/release-pipelines/`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

final RegExp _markerPattern = RegExp(r'^<!-- file: (\S+) -->$');

String _requireEnv(String key) {
  final String? value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    fail('$key must be set by //docs:release_pipelines_doc_test');
  }
  return value;
}

Map<String, List<int>> _loadSnippetFiles(Runfiles runfiles, String rlocations) {
  final files = <String, List<int>>{};
  for (final String rloc in rlocations.split(RegExp(r'\s+'))) {
    if (rloc.isEmpty) continue;
    final int slash = rloc.indexOf('/');
    if (slash < 0 || slash + 1 >= rloc.length) {
      fail('unexpected rlocationpath format: $rloc');
    }
    final String repoRelative = rloc.substring(slash + 1);
    if (!repoRelative.startsWith('docs/')) {
      fail('snippet runfile is not under docs/: $repoRelative');
    }
    final String relativeToDocs = repoRelative.substring('docs/'.length);
    files[relativeToDocs] = File(
      runfiles.rlocation(rloc),
    ).readAsBytesSync();
  }
  return files;
}

class _Block {
  const _Block(this.path, this.bytes);

  final String path;
  final List<int> bytes;
}

List<_Block> _parseBlocks(String markdown) {
  final List<String> lines = markdown.split('\n');
  final blocks = <_Block>[];
  final seen = <String>{};
  var index = 0;
  while (index < lines.length) {
    final String line = lines[index];
    if (line.startsWith('```')) {
      fail(
        'FAIL: the fenced block at line ${index + 1} of '
        'rules_flutter/docs/release-pipelines.md has no line above it naming '
        'its file.\n'
        'Fix: add `<!-- file: snippets/release-pipelines/<name> -->` '
        'immediately above the fence and copy that file into the block.',
      );
    }
    final RegExpMatch? marker = _markerPattern.firstMatch(line);
    if (marker == null) {
      index++;
      continue;
    }
    final String path = marker.group(1)!;
    if (!seen.add(path)) {
      fail(
        'FAIL: rules_flutter/docs/release-pipelines.md names snippet file '
        '`$path` more than once (line ${index + 1}).\n'
        'Fix: keep one fenced block per snippet file.',
      );
    }
    final int fenceIndex = index + 1;
    if (fenceIndex >= lines.length || !lines[fenceIndex].startsWith('```')) {
      fail(
        'FAIL: the snippet marker for `$path` at line ${index + 1} of '
        'rules_flutter/docs/release-pipelines.md is not immediately followed '
        'by a fenced code block.\n'
        'Fix: put the ` ``` ` fence on the next line after the marker.',
      );
    }
    int closingIndex = fenceIndex + 1;
    while (closingIndex < lines.length &&
        !lines[closingIndex].startsWith('```')) {
      closingIndex++;
    }
    if (closingIndex >= lines.length) {
      fail(
        'FAIL: the fenced block for `$path` in '
        'rules_flutter/docs/release-pipelines.md is not closed.\n'
        'Fix: add the closing ` ``` ` fence after the file contents.',
      );
    }
    final List<String> body = lines.sublist(fenceIndex + 1, closingIndex);
    blocks.add(_Block(path, utf8.encode('${body.join('\n')}\n')));
    index = closingIndex + 1;
  }
  return blocks;
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

void main() {
  final runfiles = Runfiles.create();
  final String doc = File(
    runfiles.rlocation(_requireEnv('RELEASE_PIPELINES_DOC_RLOCATION')),
  ).readAsStringSync();
  final Map<String, List<int>> snippetFiles = _loadSnippetFiles(
    runfiles,
    _requireEnv('SNIPPET_RLOCATIONS'),
  );
  final List<_Block> blocks = _parseBlocks(doc);

  test('every fenced snippet equals its file in snippets/release-pipelines', () {
    final seen = <String>{};
    for (final block in blocks) {
      seen.add(block.path);
      final List<int>? fileBytes = snippetFiles[block.path];
      if (fileBytes == null) {
        fail(
          'FAIL: the fenced block for `${block.path}` in '
          'rules_flutter/docs/release-pipelines.md names a file that was not '
          'provided as a runfile.\n'
          'Fix: declare rules_flutter/docs/${block.path} in '
          '//docs:release_pipelines_snippets.',
        );
      }
      if (!_sameBytes(block.bytes, fileBytes)) {
        fail(
          'FAIL: the fenced block for `${block.path}` in '
          'rules_flutter/docs/release-pipelines.md differs from '
          'rules_flutter/docs/${block.path}.\n'
          'Fix: copy rules_flutter/docs/${block.path} byte for byte into that '
          'fenced block in rules_flutter/docs/release-pipelines.md (the block '
          'ends with a single newline).',
        );
      }
    }
    for (final String path in snippetFiles.keys) {
      if (!seen.contains(path)) {
        fail(
          'FAIL: snippet file rules_flutter/docs/$path has no fenced block in '
          'rules_flutter/docs/release-pipelines.md.\n'
          'Fix: add `<!-- file: $path -->` immediately above a fenced block '
          'that contains the file byte for byte.',
        );
      }
    }
  });
}
