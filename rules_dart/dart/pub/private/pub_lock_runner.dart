/// YAML batch decoding via `yaml2json` and Bazel test runner for `pub_lock_test`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

import 'pub_lock_check.dart';

/// Exception thrown when `yaml2json` fails or a file is not a single mapping.
class YamlDecodeException implements Exception {
  /// Creates a YAML decode exception with [message].
  YamlDecodeException(this.message);

  /// Human-readable description of the YAML error.
  final String message;

  @override
  String toString() => message;
}

/// Runs `yaml2json --batch` over [files] and returns decoded top-level mappings
/// keyed by each entry's `path`.
///
/// Mirrors `yaml2json.bzl`: rejects multi-document files, duplicate mapping
/// keys, and non-mapping top-level values; empty or comment-only files return
/// an empty map `{}`.
Map<String, Map<String, Object?>> decodeYamlBatch(
  String yaml2jsonPath,
  List<({String path, String label})> files,
) {
  if (files.isEmpty) return const {};
  final uniquePaths = <String>[];
  final seen = <String>{};
  for (final entry in files) {
    if (seen.add(entry.path)) uniquePaths.add(entry.path);
  }

  final ProcessResult result = Process.runSync(
    yaml2jsonPath,
    ['--batch', ...uniquePaths],
    environment: Platform.isWindows
        ? {'SYSTEMROOT': Platform.environment['SYSTEMROOT'] ?? ''}
        : const {},
    includeParentEnvironment: false,
  );
  if (result.exitCode != 0) {
    final String rawErr = (result.stderr as String).trim();
    final String rawOut = (result.stdout as String).trim();
    var message = rawErr.isNotEmpty ? rawErr : rawOut;
    for (final entry in files) {
      message = message.replaceAll(entry.path, entry.label);
    }
    throw YamlDecodeException('cannot read YAML: $message');
  }

  final docsByPath = <String, List<Map<String, Object?>>>{
    for (final path in uniquePaths) path: [],
  };
  for (final String line in const LineSplitter().convert(
    result.stdout as String,
  )) {
    if (line.trim().isEmpty) continue;
    final Object? decoded = jsonDecode(line);
    if (decoded is! Map<String, Object?>) {
      throw YamlDecodeException(
        'cannot read YAML: unexpected yaml2json output line: $line',
      );
    }
    final filePath = decoded['file'] as String?;
    if (filePath == null || !docsByPath.containsKey(filePath)) {
      throw YamlDecodeException(
        'cannot read YAML: unexpected file path "$filePath" in yaml2json output',
      );
    }
    docsByPath[filePath]!.add(decoded);
  }

  final out = <String, Map<String, Object?>>{};
  for (final entry in files) {
    final List<Map<String, Object?>> fileDocs = docsByPath[entry.path]!;
    if (fileDocs.length > 1) {
      throw YamlDecodeException(
        '${entry.label}: holds ${fileDocs.length} YAML documents; it must hold one',
      );
    }
    for (final doc in fileDocs) {
      if (doc['duplicate_keys'] == true) {
        throw YamlDecodeException(
          '${entry.label}: a mapping repeats a key; YAML forbids duplicate keys',
        );
      }
      final Object? data = doc['data'];
      if (data != null && data is! Map<String, Object?>) {
        final kind = data is List ? 'list' : 'scalar';
        throw YamlDecodeException(
          '${entry.label}: expected a mapping at the top level, got a $kind',
        );
      }
    }
    final Object? value = fileDocs.isEmpty ? null : fileDocs.first['data'];
    out[entry.path] = value is Map<String, Object?> ? value : const {};
  }
  return out;
}

/// Executes the `pub_lock_test` runner against [configPath], returning `0` on
/// success and `1` on mismatch or error.
int runPubLockCheck(String configPath) {
  final Runfiles? runfiles = File(configPath).isAbsolute
      ? Runfiles.tryCreate()
      : Runfiles.create();
  String resolvePath(String pathOrRlocation) {
    if (File(pathOrRlocation).isAbsolute) return pathOrRlocation;
    if (runfiles != null) return runfiles.rlocation(pathOrRlocation);
    return pathOrRlocation;
  }

  final String resolvedConfig = resolvePath(configPath);
  final Object? decodedConfig = jsonDecode(
    File(resolvedConfig).readAsStringSync(),
  );
  if (decodedConfig is! Map<String, Object?>) {
    stderr.writeln('pub_lock_test: invalid config JSON in $configPath');
    return 1;
  }

  final sdkVersion = decodedConfig['sdk_version']! as String;
  final yaml2jsonRlocation = decodedConfig['yaml2json']! as String;
  final String yaml2jsonPath = File(resolvePath(yaml2jsonRlocation))
      .absolute
      .path;

  final lockSpec = decodedConfig['lock']! as Map<String, Object?>;
  final pubspecSpec = decodedConfig['pubspec']! as Map<String, Object?>;
  final List<Object?> memberSpecs =
      (decodedConfig['workspace_members'] as List<Object?>?) ?? const [];
  final List<Object?> overrideSpecs =
      (decodedConfig['overrides'] as List<Object?>?) ?? const [];

  final filesToDecode = <({String path, String label})>[];
  String resolveFile(Map<String, Object?> spec) {
    final String path = File(resolvePath(spec['rlocation']! as String))
        .absolute
        .path;
    filesToDecode.add((path: path, label: spec['label']! as String));
    return path;
  }

  final String lockPath = resolveFile(lockSpec);
  final String rootPath = resolveFile(pubspecSpec);
  final memberPaths = <String>[
    for (final Object? m in memberSpecs)
      resolveFile(m! as Map<String, Object?>),
  ];
  final overridePaths = <String>[
    for (final Object? o in overrideSpecs)
      resolveFile(o! as Map<String, Object?>),
  ];

  final Map<String, Map<String, Object?>> yamlData;
  try {
    yamlData = decodeYamlBatch(yaml2jsonPath, filesToDecode);
  } on YamlDecodeException catch (e) {
    stderr.writeln(e.message);
    stderr.writeln('\nRun: $pubGetCommand');
    return 1;
  }

  Map<String, Object?>? rootOverrides;
  final memberOverrides = <String, Map<String, Object?>>{};
  for (var i = 0; i < overrideSpecs.length; i++) {
    final spec = overrideSpecs[i]! as Map<String, Object?>;
    final targetLabel = spec['target_label'] as String?;
    final Map<String, Object?> data = yamlData[overridePaths[i]]!;
    if (targetLabel == null || targetLabel == pubspecSpec['label']) {
      rootOverrides = data;
    } else {
      memberOverrides[targetLabel] = data;
    }
  }

  final members = <PubspecInput>[
    for (var i = 0; i < memberSpecs.length; i++)
      (
        label: (memberSpecs[i]! as Map<String, Object?>)['label']! as String,
        dir: (memberSpecs[i]! as Map<String, Object?>)['dir']! as String,
        data: yamlData[memberPaths[i]]!,
      ),
  ];

  final List<String> differences = checkPubLock((
    sdkVersion: sdkVersion,
    lockLabel: lockSpec['label']! as String,
    lockDir: lockSpec['dir']! as String,
    lockData: yamlData[lockPath]!,
    rootPubspec: (
      label: pubspecSpec['label']! as String,
      dir: pubspecSpec['dir']! as String,
      data: yamlData[rootPath]!,
    ),
    workspaceMembers: members,
    rootOverrides: rootOverrides,
    memberOverrides: memberOverrides,
  ));

  if (differences.isEmpty) {
    stdout.writeln(
      '${lockSpec['label']} agrees with ${pubspecSpec['label']}'
      '${members.isEmpty ? '' : ' and ${members.length} workspace member(s)'}'
      ' (Dart $sdkVersion).',
    );
    return 0;
  }

  stderr.writeln(formatPubLockFailure(differences));
  return 1;
}
