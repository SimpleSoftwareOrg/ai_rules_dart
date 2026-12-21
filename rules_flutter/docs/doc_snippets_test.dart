/// Verifies that the file-backed fenced snippets in a documentation page equal
/// the files named on the line above each fence.
///
/// The page and its snippet files are given by runfile environment variables.
/// `REQUIRE_FILE_FOR_EVERY_BLOCK=1` makes every fenced block file-backed; when
/// it is unset or `0`, only blocks with a `<!-- file: ... -->` marker are
/// checked and the other fenced blocks stay inline.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

final RegExp _markerPattern = RegExp(r'^<!-- file: (\S+) -->$');

String _requireEnv(String key) {
  final String? value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    fail('$key must be set by the doc snippet test target');
  }
  return value;
}

String _repoRelative(String rlocation) {
  final int slash = rlocation.indexOf('/');
  if (slash < 0 || slash + 1 >= rlocation.length) {
    fail('unexpected rlocationpath format: $rlocation');
  }
  return rlocation.substring(slash + 1);
}

String _displayDocPath(String docRlocation) {
  final String repoRelative = _repoRelative(docRlocation);
  if (!repoRelative.startsWith('docs/')) {
    fail('doc runfile is not under docs/: $repoRelative');
  }
  return 'rules_flutter/$repoRelative';
}

Map<String, List<int>> _loadSnippetFiles(Runfiles runfiles, String rlocations) {
  final files = <String, List<int>>{};
  for (final String rloc in rlocations.split(RegExp(r'\s+'))) {
    if (rloc.isEmpty) continue;
    final String repoRelative = _repoRelative(rloc);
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

List<_Block> _parseBlocks(
  String markdown, {
  required bool requireFileForEveryBlock,
  required String docPath,
}) {
  final List<String> lines = markdown.split('\n');
  final blocks = <_Block>[];
  final seen = <String>{};
  var index = 0;
  while (index < lines.length) {
    final String line = lines[index];
    if (line.startsWith('```')) {
      if (requireFileForEveryBlock) {
        fail(
          'FAIL: the fenced block at line ${index + 1} of $docPath has no line '
          'above it naming its file.\n'
          'Fix: add `<!-- file: snippets/<dir>/<name> -->` immediately above '
          'the fence and copy that file into the block.',
        );
      }
      index++;
      continue;
    }
    final RegExpMatch? marker = _markerPattern.firstMatch(line);
    if (marker == null) {
      index++;
      continue;
    }
    final String path = marker.group(1)!;
    if (!seen.add(path)) {
      fail(
        'FAIL: $docPath names snippet file `$path` more than once '
        '(line ${index + 1}).\n'
        'Fix: keep one fenced block per snippet file.',
      );
    }
    final int fenceIndex = index + 1;
    if (fenceIndex >= lines.length || !lines[fenceIndex].startsWith('```')) {
      fail(
        'FAIL: the snippet marker for `$path` at line ${index + 1} of '
        '$docPath is not immediately followed by a fenced code block.\n'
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
        'FAIL: the fenced block for `$path` in $docPath is not closed.\n'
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
  final String docRlocation = _requireEnv('DOC_RLOCATION');
  final String docPath = _displayDocPath(docRlocation);
  final runfiles = Runfiles.create();
  final String doc = File(runfiles.rlocation(docRlocation)).readAsStringSync();
  final Map<String, List<int>> snippetFiles = _loadSnippetFiles(
    runfiles,
    _requireEnv('SNIPPET_RLOCATIONS'),
  );
  final requireFileForEveryBlock =
      _requireEnv('REQUIRE_FILE_FOR_EVERY_BLOCK') == '1';
  final List<_Block> blocks = _parseBlocks(
    doc,
    requireFileForEveryBlock: requireFileForEveryBlock,
    docPath: docPath,
  );

  test('every file-backed fenced snippet in $docPath equals its file', () {
    final seen = <String>{};
    for (final block in blocks) {
      seen.add(block.path);
      final List<int>? fileBytes = snippetFiles[block.path];
      if (fileBytes == null) {
        fail(
          'FAIL: the fenced block for `${block.path}` in $docPath names a file '
          'that was not provided as a runfile.\n'
          'Fix: declare rules_flutter/docs/${block.path} in the snippet '
          'filegroup that $docPath uses.',
        );
      }
      if (!_sameBytes(block.bytes, fileBytes)) {
        fail(
          'FAIL: the fenced block for `${block.path}` in $docPath differs from '
          'rules_flutter/docs/${block.path}.\n'
          'Fix: copy rules_flutter/docs/${block.path} byte for byte into that '
          'fenced block in $docPath (the block ends with a single newline).',
        );
      }
    }
    for (final String path in snippetFiles.keys) {
      if (!seen.contains(path)) {
        fail(
          'FAIL: snippet file rules_flutter/docs/$path has no fenced block in '
          '$docPath.\n'
          'Fix: add `<!-- file: $path -->` immediately above a fenced block '
          'that contains the file byte for byte.',
        );
      }
    }
  });
}
