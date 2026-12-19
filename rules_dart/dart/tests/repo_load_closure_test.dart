/// Regression test ensuring pub and SDK repository rules never load `versions.bzl`.
///
/// Bazel invalidates and re-fetches every repository whose repository rule
/// transitively loads a modified `.bzl` file. Keeping `dart/private/versions.bzl`
/// out of the `.bzl` load closures of `@pub_*` (`pub_lock_package`,
/// `pub_lock_git_package`, `pub_lock_scc_package`, `pub_package`),
/// `@dart_pub_scanner` (`pub_scanner_repo`), `@rules_dart_tools*`
/// (`prebuilt_tools`), and `@dart_<platform>` / `@dart_*_cross_*` (`sdk_repo`)
/// ensures adding a new SDK version in `versions.bzl` does not re-fetch existing
/// pub packages or unchanged SDKs.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const String _versionsBzl = 'dart/private/versions.bzl';

final RegExp _stringArg = RegExp('''"([^"]*)"|'([^']*)' '''.trim());

/// Extracts top-level `load("target", ...)` target labels from Starlark [source].
///
/// Ignores `#` comments and triple-quoted strings (such as generated BUILD
/// file templates inside repository rules).
List<String> extractLoadTargets(String source) {
  final targets = <String>[];
  var inTripleDouble = false;
  var inTripleSingle = false;
  var collectingLoad = false;
  final loadBuffer = StringBuffer();

  for (final String rawLine in source.split('\n')) {
    final String line = rawLine.trimRight();
    if (!collectingLoad) {
      // Track triple-quoted strings line-by-line when not inside a load() call.
      var i = 0;
      final bool startedInString = inTripleDouble || inTripleSingle;
      while (i < line.length) {
        if (inTripleDouble) {
          if (line.startsWith('"""', i)) {
            inTripleDouble = false;
            i += 3;
          } else {
            i++;
          }
        } else if (inTripleSingle) {
          if (line.startsWith("'''", i)) {
            inTripleSingle = false;
            i += 3;
          } else {
            i++;
          }
        } else if (line[i] == '#') {
          break;
        } else if (line.startsWith('"""', i)) {
          inTripleDouble = true;
          i += 3;
        } else if (line.startsWith("'''", i)) {
          inTripleSingle = true;
          i += 3;
        } else if (line[i] == '"' || line[i] == "'") {
          final String quote = line[i];
          i++;
          while (i < line.length && line[i] != quote) {
            if (line[i] == r'\') i++;
            i++;
          }
          i++;
        } else {
          i++;
        }
      }
      if (startedInString) continue;
      if (line.startsWith('load(')) {
        collectingLoad = true;
        loadBuffer.clear();
        loadBuffer.writeln(line);
        if (line.contains(')')) {
          collectingLoad = false;
          final RegExpMatch? first = _stringArg.firstMatch(
            loadBuffer.toString(),
          );
          if (first != null) {
            targets.add((first.group(1) ?? first.group(2))!);
          }
        }
      }
    } else {
      loadBuffer.writeln(line);
      if (line.contains(')')) {
        collectingLoad = false;
        final RegExpMatch? first = _stringArg.firstMatch(loadBuffer.toString());
        if (first != null) {
          targets.add((first.group(1) ?? first.group(2))!);
        }
      }
    }
  }
  return targets;
}

/// Resolves a Starlark load label inside `rules_dart` relative to [fromPath].
///
/// Returns `null` for external repository loads (e.g. `@bazel_skylib//...`).
String? resolveRulesDartPath(String fromPath, String loadTarget) {
  var target = loadTarget;
  if (target.startsWith('@rules_dart//')) {
    target = '//${target.substring('@rules_dart//'.length)}';
  } else if (target.startsWith('@')) {
    return null;
  }
  if (target.startsWith(':')) {
    final int slash = fromPath.lastIndexOf('/');
    final String pkg = slash >= 0 ? fromPath.substring(0, slash) : '';
    final String file = target.substring(1);
    return pkg.isEmpty ? file : '$pkg/$file';
  }
  if (target.startsWith('//')) {
    final String rest = target.substring(2);
    final int colon = rest.indexOf(':');
    if (colon < 0) return rest;
    final String pkg = rest.substring(0, colon);
    final String file = rest.substring(colon + 1);
    return pkg.isEmpty ? file : '$pkg/$file';
  }
  return null;
}

/// Returns the transitive set of `rules_dart` `.bzl` paths loaded from [root].
Set<String> transitiveClosure(Runfiles runfiles, String root) {
  final visited = <String>{};
  final queue = <String>[root];
  while (queue.isNotEmpty) {
    final String current = queue.removeLast();
    if (!visited.add(current)) continue;
    final String resolved = runfiles.rlocation('_main/$current');
    final file = File(resolved);
    if (!file.existsSync()) {
      fail(
        'Missing $current in runfiles ($resolved) while walking from $root. '
        'Add its bzl_library to repo_load_closure_test data.',
      );
    }
    for (final String target in extractLoadTargets(file.readAsStringSync())) {
      final String? next = resolveRulesDartPath(current, target);
      if (next != null && !visited.contains(next)) {
        queue.add(next);
      }
    }
  }
  return visited;
}

void main(List<String> args) {
  final runfiles = Runfiles.create();

  const isolatedRoots = <String>[
    'dart/pub/private/pub_lock_package.bzl',
    'dart/pub/internal/pub_lock_package.bzl',
    'dart/pub/internal/pub_lock_scc.bzl',
    'dart/pub/private/pub_repository.bzl',
    'dart/pub/internal/pub_scanner.bzl',
    'dart/private/prebuilt_tools.bzl',
    'dart/private/sdk_repo.bzl',
  ];

  for (final root in isolatedRoots) {
    test('$root does not transitively load $_versionsBzl', () {
      final Set<String> closure = transitiveClosure(runfiles, root);
      expect(
        closure,
        isNot(contains(_versionsBzl)),
        reason:
            '$root must not load $_versionsBzl; closure: ${closure.toList()..sort()}',
      );
    });
  }

  test(
    'dart/repositories.bzl still loads $_versionsBzl (positive control)',
    () {
      final Set<String> closure = transitiveClosure(
        runfiles,
        'dart/repositories.bzl',
      );
      expect(closure, contains(_versionsBzl));
    },
  );

  test('bzl_library rlocationpaths arguments exclude $_versionsBzl', () {
    expect(args, isNotEmpty);
    for (final rpath in args) {
      expect(
        rpath,
        isNot(endsWith(_versionsBzl)),
        reason:
            'bzl_library closure unexpectedly includes $_versionsBzl: $rpath',
      );
    }
  });
}
