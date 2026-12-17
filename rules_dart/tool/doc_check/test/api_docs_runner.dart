/// Verifies that every public `.bzl` file has an extract and Markdown page,
/// every public attribute has doc text, and `docs/api/` matches rendered output.
library;

import 'dart:io';

import 'package:doc_check/checker.dart';
import 'package:doc_check/markdown.dart';
import 'package:doc_check/stardoc_model.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main(List<String> args) {
  final runfiles = Runfiles.create();
  var apiTxtRloc = '';
  final extractRlocs = <String>[];
  final bzlRlocs = <String>[];
  final existingDocRlocs = <String>[];
  var section = 'extracts';
  for (final arg in args) {
    if (arg.startsWith('--api-txt=')) {
      apiTxtRloc = arg.substring('--api-txt='.length);
    } else if (arg == '--bzl') {
      section = 'bzl';
    } else if (arg == '--docs') {
      section = 'docs';
    } else if (arg.isNotEmpty) {
      switch (section) {
        case 'extracts':
          extractRlocs.add(arg);
        case 'bzl':
          bzlRlocs.add(arg);
        case 'docs':
          existingDocRlocs.add(arg);
      }
    }
  }

  String requiredFile(String rloc) {
    final String path = runfiles.rlocation(rloc);
    if (!File(path).existsSync()) fail('missing runfile: $rloc ($path)');
    return path;
  }

  final List<ModuleDoc> modules = decodeExtracts([
    for (final e in extractRlocs) File(requiredFile(e)).readAsBytesSync(),
  ]);
  final String apiText = File(requiredFile(apiTxtRloc)).readAsStringSync();

  test('every public .bzl file has an extract and generated page', () {
    expect(bzlRlocs, isNotEmpty, reason: 'no public .bzl candidates passed');
    final Set<String> extractFiles = {
      for (final m in modules)
        if (isPublicExtractFile(m.file)) m.file,
    };
    final Map<String, String> rendered = renderApiDocs(
      modules,
      repo: 'rules_dart',
      apiText: apiText,
    );
    final missingExtracts = <String>[];
    final missingPages = <String>[];
    for (final rloc in bzlRlocs) {
      if (!rloc.startsWith('_main/')) continue;
      final String relPath = rloc.substring('_main/'.length);
      final String source = File(requiredFile(rloc)).readAsStringSync();
      if (!isPublicBzlSource(relPath, source)) continue;
      final String label = labelFromRelativePath(relPath);
      if (!extractFiles.contains(label)) {
        missingExtracts.add(label);
      }
      final String page = pageNameForLabel(label);
      if (!rendered.containsKey(page)) {
        missingPages.add('$label -> docs/api/$page');
      }
    }
    expect(
      missingExtracts,
      isEmpty,
      reason: 'Public .bzl files missing starlark_doc_extract in //docs',
    );
    expect(
      missingPages,
      isEmpty,
      reason: 'Public .bzl files missing rendered Markdown API pages',
    );
  });

  test('every public attribute and forwarded rule attribute has doc text', () {
    final List<String> gaps = findMissingAttributeDocs(modules);
    expect(gaps, isEmpty, reason: gaps.join('\n'));
  });

  test('checked-in docs/api/ files match generated Markdown', () {
    final Map<String, String> expected = renderApiDocs(
      modules,
      repo: 'rules_dart',
      apiText: apiText,
    );
    final actual = <String, String>{};
    for (final rloc in existingDocRlocs) {
      const prefix = '_main/docs/api/';
      if (!rloc.startsWith(prefix)) continue;
      final String name = rloc.substring(prefix.length);
      actual[name] = File(requiredFile(rloc)).readAsStringSync();
    }

    final diffs = <String>[];
    for (final String name in expected.keys.toList()..sort()) {
      final String? have = actual[name];
      if (have == null) {
        diffs.add('Missing docs/api/$name');
      } else if (have != expected[name]) {
        diffs.add('Outdated docs/api/$name');
      }
    }
    for (final String name in actual.keys.toList()..sort()) {
      if (!expected.containsKey(name)) {
        diffs.add('Stale docs/api/$name (no longer generated)');
      }
    }
    expect(
      diffs,
      isEmpty,
      reason:
          '${diffs.join('\n')}\n'
          'Regenerate with `bazel run //docs:render_api_docs` inside rules_dart/.',
    );
  });
}
