/// Writes the generated API reference Markdown files into `docs/api/`.
///
/// Run `bazel run //docs:render_api_docs` inside `rules_dart/`.
library;

import 'dart:io';

import 'package:doc_check/checker.dart';
import 'package:doc_check/markdown.dart';
import 'package:doc_check/stardoc_model.dart';
import 'package:runfiles/runfiles.dart';

String _env(String key) {
  final String? value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    throw StateError(
      '$key is not set; run via `bazel run //docs:render_api_docs`',
    );
  }
  return value;
}

void main(List<String> args) {
  final String workspace = _env('BUILD_WORKSPACE_DIRECTORY');
  final runfiles = Runfiles.create();
  var apiTxtRloc = '';
  final extractRlocs = <String>[];
  for (final arg in args) {
    if (arg.startsWith('--api-txt=')) {
      apiTxtRloc = arg.substring('--api-txt='.length);
    } else if (!arg.startsWith('--') && arg.isNotEmpty) {
      extractRlocs.add(arg);
    }
  }
  if (apiTxtRloc.isEmpty || extractRlocs.isEmpty) {
    throw StateError(
      'Expected --api-txt=RLOC and extract rlocations; '
      'run via `bazel run //docs:render_api_docs`.',
    );
  }
  final String apiText = File(runfiles.rlocation(apiTxtRloc))
      .readAsStringSync();
  final List<ModuleDoc> modules = decodeExtracts([
    for (final e in extractRlocs) File(runfiles.rlocation(e)).readAsBytesSync(),
  ]);
  final Map<String, String> files = renderApiDocs(
    modules,
    repo: 'rules_dart',
    apiText: apiText,
  );

  final outDir = Directory('$workspace/docs/api')..createSync(recursive: true);
  final Set<String> expectedNames = files.keys.toSet();
  for (final FileSystemEntity entity in outDir.listSync()) {
    if (entity is! File) continue;
    final String name = entity.uri.pathSegments.last;
    if (!expectedNames.contains(name)) {
      entity.deleteSync();
    }
  }
  for (final MapEntry<String, String> entry in files.entries) {
    File('${outDir.path}/${entry.key}').writeAsStringSync(entry.value);
  }
  stdout.writeln(
    'Wrote ${files.length} API reference files to ${outDir.path}.',
  );
}
