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
  '@rules_dart//dart:ide.bzl',
  '@rules_dart//dart:providers.bzl',
  '@rules_dart//dart:repositories.bzl',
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

String _normalizeRelPath(String path) => path.replaceAll(r'\', '/');

String _unescapeManifest(String text) => text.replaceAllMapped(
  RegExp(r'\\([snb])'),
  (Match m) => switch (m[1]) {
    's' => ' ',
    'n' => '\n',
    _ => r'\',
  },
);

(String, String)? _parseManifestLine(String line) {
  if (line.startsWith(' ')) {
    final int sep = line.indexOf(' ', 1);
    if (sep <= 1) return null;
    return (
      _unescapeManifest(line.substring(1, sep)),
      _unescapeManifest(line.substring(sep + 1)),
    );
  }
  final int sep = line.indexOf(' ');
  if (sep <= 0) return null;
  return (line.substring(0, sep), line.substring(sep + 1));
}

Map<String, String> _loadFromManifest(String manifestPath) {
  final files = <String, String>{};
  for (final String line in File(manifestPath).readAsLinesSync()) {
    final (String, String)? entry = _parseManifestLine(line);
    if (entry == null) continue;
    final (String rpath, String targetPath) = entry;
    if (!rpath.startsWith('_main/')) continue;
    final String rel = rpath.substring('_main/'.length);
    if (_isStarlarkOrBuild(rel)) {
      files[rel] = File(targetPath).readAsStringSync();
    }
  }
  return files;
}

Map<String, String> _loadFromTree(Directory mainRoot) {
  final files = <String, String>{};
  final String normRoot = _normalizeRelPath(mainRoot.path);
  final prefix = normRoot.endsWith('/') ? normRoot : '$normRoot/';
  for (final FileSystemEntity entity in mainRoot.listSync(recursive: true)) {
    if (!FileSystemEntity.isFileSync(entity.path)) continue;
    final String normPath = _normalizeRelPath(entity.path);
    if (!normPath.startsWith(prefix)) continue;
    final String rel = normPath.substring(prefix.length);
    if (_isStarlarkOrBuild(rel)) {
      files[rel] = File(entity.path).readAsStringSync();
    }
  }
  return files;
}

Map<String, String> _loadMainStarlarkFiles(Runfiles runfiles) {
  final String? manifestPath = Platform.environment['RUNFILES_MANIFEST_FILE'];
  if (manifestPath != null && manifestPath.isNotEmpty) {
    return _loadFromManifest(manifestPath);
  }

  final Directory mainRoot = File(
    runfiles.rlocation('_main/flutter/tests/BUILD.bazel'),
  ).parent.parent.parent;
  return _loadFromTree(mainRoot);
}

String? _findLiveManifest() {
  final String? envManifest = Platform.environment['RUNFILES_MANIFEST_FILE'];
  if (envManifest != null &&
      envManifest.isNotEmpty &&
      File(envManifest).existsSync()) {
    return envManifest;
  }
  final String? runfilesDir = Platform.environment['RUNFILES_DIR'];
  if (runfilesDir == null || runfilesDir.isEmpty) return null;
  for (final candidate in [
    '$runfilesDir${Platform.pathSeparator}MANIFEST',
    '${runfilesDir}_manifest',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

void main() {
  final runfiles = Runfiles.create();
  final Map<String, String> files = _loadMainStarlarkFiles(runfiles);

  test(
    'all rules_flutter loads target public or internal rules_dart files',
    () {
      expect(files, isNotEmpty);
      expect(
        files.keys,
        containsAll(<String>[
          'flutter/BUILD.bazel',
          'flutter/extensions.bzl',
          'flutter/debug_agent/BUILD.bazel',
          'flutter/debug_agent/unset.bzl',
          'flutter/internal/BUILD.bazel',
          'flutter/platforms/BUILD.bazel',
          'flutter/settings/BUILD.bazel',
          'flutter/private/BUILD.bazel',
          'flutter/private/build_settings.bzl',
          'flutter/private/flutter_kernel_module.bzl',
          'flutter/private/flutter_pub.bzl',
          'flutter/private/swiftpm_swift_header.bzl',
          'flutter/private/settings/BUILD.bazel',
          'flutter/private/settings/apple_backend.bzl',
          'flutter/private/swiftpm_model/BUILD.bazel',
          'flutter/private/swiftpm_model/validate.bzl',
          'flutter/private/android_model/extension.bzl',
          'flutter/private/android_model/targets.bzl',
          'flutter/private/android_model/testing/BUILD.bazel',
          'flutter/private/apple_model/extension.bzl',
          'flutter/private/apple_model/targets.bzl',
          'flutter/private/apple_model/tests/BUILD.bazel',
          'flutter/private/tools/BUILD.bazel',
          'flutter/tests/BUILD.bazel',
          'flutter/tests/corpus/BUILD.bazel',
          'flutter/tests/corpus/aspects.bzl',
        ]),
      );
      final violations = <String>[];
      for (final String path in files.keys.toList()..sort()) {
        violations.addAll(_checkFile(path, files[path]!));
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    },
  );

  test(
    'manifest mode and tree mode discover the same Starlark/BUILD files',
    () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'rules_dart_loads_test_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));

      final String sep = Platform.pathSeparator;
      final mainDir = Directory('${tmp.path}${sep}_main')..createSync();
      final relFiles = <String, String>{
        'flutter${sep}internal${sep}BUILD.bazel':
            'exports_files(["BUILD.bazel"])\n',
        'flutter${sep}private${sep}settings${sep}BUILD.bazel': '# settings\n',
        'flutter${sep}private${sep}settings${sep}apple_backend.bzl':
            'VAL = 1\n',
        'flutter${sep}private${sep}swiftpm_model${sep}validate.bzl':
            'VAL = 2\n',
        'flutter${sep}debug_agent${sep}BUILD.bazel': '# debug_agent\n',
        'flutter${sep}tests${sep}BUILD.bazel': '# tests\n',
        'flutter${sep}notes.txt': 'ignored\n',
      };
      final manifestLines = <String>[
        'rules_dart+/dart/defs.bzl ${tmp.path}${sep}external_ignored.bzl',
      ];
      for (final MapEntry<String, String> entry in relFiles.entries) {
        final f = File('${mainDir.path}$sep${entry.key}');
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(entry.value);
        final rpath = '_main/${_normalizeRelPath(entry.key)}';
        manifestLines.add('$rpath ${f.path}');
      }
      final manifestFile = File('${tmp.path}${sep}MANIFEST')
        ..writeAsStringSync('${manifestLines.join('\n')}\n');

      final Map<String, String> fromTree = _loadFromTree(mainDir);
      final Map<String, String> fromManifest = _loadFromManifest(
        manifestFile.path,
      );
      expect(fromManifest, equals(fromTree));
      expect(
        fromTree.keys,
        unorderedEquals(<String>[
          'flutter/internal/BUILD.bazel',
          'flutter/private/settings/BUILD.bazel',
          'flutter/private/settings/apple_backend.bzl',
          'flutter/private/swiftpm_model/validate.bzl',
          'flutter/debug_agent/BUILD.bazel',
          'flutter/tests/BUILD.bazel',
        ]),
      );
      expect(
        _normalizeRelPath(r'flutter\tests\BUILD.bazel'),
        'flutter/tests/BUILD.bazel',
      );

      final String? liveManifest = _findLiveManifest();
      final String? runfilesDir = Platform.environment['RUNFILES_DIR'];
      if (liveManifest != null &&
          runfilesDir != null &&
          Directory('$runfilesDir${sep}_main').existsSync()) {
        final Map<String, String> liveTree = _loadFromTree(
          Directory('$runfilesDir${sep}_main'),
        );
        final Map<String, String> liveFromManifest = _loadFromManifest(
          liveManifest,
        );
        expect(liveFromManifest.keys.toSet(), equals(liveTree.keys.toSet()));
      }
    },
  );
}
