/// Verifies every `@rules_dart` load in `rules_flutter` targets only public
/// files or `internal` folders (`dart/internal`, `dart/pub/internal`).
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const Set<String> _publicFiles = {
  '@rules_dart//dart:analyze.bzl',
  '@rules_dart//dart:defs.bzl',
  '@rules_dart//dart:extensions.bzl',
  '@rules_dart//dart:providers.bzl',
  '@rules_dart//dart:toolchain.bzl',
  '@rules_dart//dart:utils.bzl',
  '@rules_dart//dart/pub:defs.bzl',
  '@rules_dart//dart/pub:extensions.bzl',
  '@rules_dart//dart/pub/plan:defs.bzl',
};

const Set<String> _publicUtilsSymbols = {
  'DartKernelInfo',
  'collect_packages',
  'collect_transitive_srcs',
  'dart_analyzable_info',
  'dart_info',
  'dart_info_no_package',
  'derive_lib_root',
  'derive_package_name',
  'generate_package_config',
  'runfiles_path',
};

const Set<String> _movedShimPaths = {
  '@rules_dart//dart:import_check.bzl',
  '@rules_dart//dart:prebuilt_tools.bzl',
  '@rules_dart//dart:project.bzl',
  '@rules_dart//dart:repositories.bzl',
  '@rules_dart//dart/pub:pinned_sources.bzl',
  '@rules_dart//dart/pub:project.bzl',
  '@rules_dart//dart/pub:pub_lock_hub.bzl',
  '@rules_dart//dart/pub:pub_lock_package.bzl',
  '@rules_dart//dart/pub:pub_lock_scc.bzl',
  '@rules_dart//dart/pub:pub_plan.bzl',
  '@rules_dart//dart/pub:pub_scan.bzl',
  '@rules_dart//dart/pub:pub_scanner.bzl',
  '@rules_dart//dart/pub:pub_scc.bzl',
  '@rules_dart//dart/pub:yaml.bzl',
};

final RegExp _loadCall = RegExp(r'\bload\s*\(([^)]*)\)', dotAll: true);
final RegExp _stringLiteral = RegExp('''"([^"]*)"|'([^']*)' '''.trim());
final RegExp _namedLoadArg = RegExp(
  r'''(?:[A-Za-z_][A-Za-z0-9_]*\s*=\s*)?(?:"([^"]*)"|'([^']*)')''',
);

bool _isAllowedTarget(String target) {
  if (!target.startsWith('@rules_dart//')) return true;
  if (_publicFiles.contains(target)) return true;
  return target.startsWith('@rules_dart//dart/internal:') ||
      target.startsWith('@rules_dart//dart/pub/internal:');
}

List<String> _checkFile(String path, String text) {
  final violations = <String>[];
  for (final RegExpMatch match in _loadCall.allMatches(text)) {
    final int line = '\n'.allMatches(text.substring(0, match.start)).length + 1;
    final String body = match.group(1)!;
    final List<Match> args = _namedLoadArg.allMatches(body).toList();
    if (args.isEmpty) continue;
    final String target = (args.first.group(1) ?? args.first.group(2))!;
    if (!_isAllowedTarget(target)) {
      violations.add(
        '$path:$line: load from non-public/non-internal rules_dart file $target',
      );
      continue;
    }
    if (target == '@rules_dart//dart:utils.bzl') {
      for (final Match arg in args.skip(1)) {
        final String symbol = (arg.group(1) ?? arg.group(2))!;
        if (!_publicUtilsSymbols.contains(symbol)) {
          violations.add(
            '$path:$line: $symbol moved out of @rules_dart//dart:utils.bzl '
            'to @rules_dart//dart/internal:utils.bzl',
          );
        }
      }
    }
  }
  for (final RegExpMatch strMatch in _stringLiteral.allMatches(text)) {
    final String value = (strMatch.group(1) ?? strMatch.group(2))!;
    if (_movedShimPaths.contains(value) &&
        !text
            .substring(
              strMatch.start > 10 ? strMatch.start - 10 : 0,
              strMatch.start,
            )
            .contains('load(')) {
      // Catch template strings emitting loads of moved shim paths (e.g. prebuilt_tools).
      final int line =
          '\n'.allMatches(text.substring(0, strMatch.start)).length + 1;
      if (path != 'flutter/tests/rules_dart_loads_test.dart') {
        violations.add(
          '$path:$line: string literal references moved path $value',
        );
      }
    }
  }
  return violations;
}

bool _isStarlarkOrBuild(String rel) =>
    rel.endsWith('.bzl') ||
    rel.endsWith('/BUILD.bazel') ||
    rel == 'BUILD.bazel';

Map<String, String> _loadMainStarlarkFiles(Runfiles runfiles) {
  final files = <String, String>{};
  final String? manifestPath = Platform.environment['RUNFILES_MANIFEST_FILE'];
  if (manifestPath != null && manifestPath.isNotEmpty) {
    for (final String line in File(manifestPath).readAsLinesSync()) {
      final int sep = line.indexOf(' ');
      if (sep <= 0) continue;
      final String rpath = line.substring(0, sep);
      if (!rpath.startsWith('_main/')) continue;
      final String rel = rpath.substring('_main/'.length);
      if (_isStarlarkOrBuild(rel)) {
        files[rel] = File(line.substring(sep + 1)).readAsStringSync();
      }
    }
    return files;
  }

  final Directory mainRoot = File(
    runfiles.rlocation('_main/flutter/tests/BUILD.bazel'),
  ).parent.parent.parent;
  final prefix = '${mainRoot.path}/';
  for (final FileSystemEntity entity in mainRoot.listSync(recursive: true)) {
    if (!FileSystemEntity.isFileSync(entity.path)) continue;
    if (!entity.path.startsWith(prefix)) continue;
    final String rel = entity.path.substring(prefix.length);
    if (_isStarlarkOrBuild(rel)) {
      files[rel] = File(entity.path).readAsStringSync();
    }
  }
  return files;
}

void main() {
  final runfiles = Runfiles.create();
  final Map<String, String> files = _loadMainStarlarkFiles(runfiles);

  test(
    'all rules_flutter loads target public or internal rules_dart files',
    () {
      expect(files, isNotEmpty);
      expect(files.keys, contains('flutter/extensions.bzl'));
      expect(files.keys, contains('flutter/private/flutter_kernel_module.bzl'));
      expect(
        files.keys,
        contains('flutter/private/android_model/extension.bzl'),
      );
      expect(files.keys, contains('flutter/private/apple_model/extension.bzl'));
      final violations = <String>[];
      for (final String path in files.keys.toList()..sort()) {
        violations.addAll(_checkFile(path, files[path]!));
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    },
  );
}
