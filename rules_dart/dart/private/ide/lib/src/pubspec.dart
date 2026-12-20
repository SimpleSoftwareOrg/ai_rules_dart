/// Reads `pubspec.yaml` metadata and resolves Dart pub workspace layouts.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

/// Metadata extracted from a single `pubspec.yaml` file.
class PubspecInfo {
  /// Creates a [PubspecInfo].
  const PubspecInfo({
    required this.dir,
    required this.name,
    required this.isWorkspaceMember,
    required this.workspaceGlobs,
    required this.languageVersion,
    required this.devDependencies,
    this.hasFlutterDependency = false,
  });

  /// Workspace-relative POSIX directory holding this `pubspec.yaml` (`""` for
  /// the repository root).
  final String dir;

  /// The package `name`, or `""` when omitted.
  final String name;

  /// Whether `resolution: workspace` is set.
  final bool isWorkspaceMember;

  /// Entries under `workspace:` (non-empty when this `pubspec.yaml` is a pub
  /// workspace root).
  final List<String> workspaceGlobs;

  /// `<major>.<minor>` language version derived from `environment.sdk`, or
  /// `""` when unstated or unbounded.
  final String languageVersion;

  /// Sorted package names listed under `dev_dependencies`.
  final List<String> devDependencies;

  /// Whether `dependencies` or `dev_dependencies` declares `flutter: sdk: flutter`.
  final bool hasFlutterDependency;
}

/// Derives a `<major>.<minor>` Dart language version from an `environment.sdk`
/// constraint string, or `""` when [sdkConstraint] is empty, unparsable, or
/// has no lower bound.
String deriveLanguageVersion(String? sdkConstraint) {
  if (sdkConstraint == null || sdkConstraint.trim().isEmpty) return '';
  try {
    final constraint = VersionConstraint.parse(sdkConstraint);
    if (constraint is Version) {
      return '${constraint.major}.${constraint.minor}';
    }
    if (constraint is VersionRange) {
      final Version? min = constraint.min;
      if (min != null) return '${min.major}.${min.minor}';
    }
    if (constraint is VersionUnion) {
      final Version? min = constraint.ranges.first.min;
      if (min != null) return '${min.major}.${min.minor}';
    }
  } on FormatException {
    return '';
  }
  return '';
}

/// Parses a `pubspec.yaml` [text] located at workspace-relative directory [dir].
PubspecInfo parsePubspec(String dir, String text) {
  final Object? doc = loadYaml(text);
  if (doc is! YamlMap) {
    return PubspecInfo(
      dir: dir,
      name: '',
      isWorkspaceMember: false,
      workspaceGlobs: const <String>[],
      languageVersion: '',
      devDependencies: const <String>[],
    );
  }
  final Object? rawName = doc['name'];
  final String name = rawName is String ? rawName.trim() : '';
  final isMember = doc['resolution'] == 'workspace';
  final workspaceGlobs = <String>[];
  final Object? rawWs = doc['workspace'];
  if (rawWs is YamlList) {
    for (final Object? entry in rawWs) {
      if (entry is String && entry.trim().isNotEmpty) {
        workspaceGlobs.add(_normalizePosix(entry.trim()));
      }
    }
  }
  var sdkConstraint = '';
  final Object? env = doc['environment'];
  if (env is YamlMap && env['sdk'] is String) {
    sdkConstraint = env['sdk'] as String;
  }
  final devDeps = <String>[];
  final Object? rawDev = doc['dev_dependencies'];
  if (rawDev is YamlMap) {
    for (final Object? key in rawDev.keys) {
      if (key is String) devDeps.add(key);
    }
    devDeps.sort();
  }
  final bool hasFlutter =
      _hasSdkFlutter(doc['dependencies']) ||
      _hasSdkFlutter(doc['dev_dependencies']);
  return PubspecInfo(
    dir: dir,
    name: name,
    isWorkspaceMember: isMember,
    workspaceGlobs: List<String>.unmodifiable(workspaceGlobs),
    languageVersion: deriveLanguageVersion(sdkConstraint),
    devDependencies: List<String>.unmodifiable(devDeps),
    hasFlutterDependency: hasFlutter,
  );
}

bool _hasSdkFlutter(Object? deps) {
  if (deps is! YamlMap) return false;
  final Object? flutter = deps['flutter'];
  return flutter is YamlMap && flutter['sdk'] == 'flutter';
}

/// Resolves `pubspec.yaml` ownership and pub workspace roots inside
/// [workspace].
class WorkspaceLayout {
  /// Creates a [WorkspaceLayout] rooted at [workspace].
  WorkspaceLayout(this.workspace);

  /// Absolute path to the Bazel workspace root.
  final String workspace;

  final Map<String, PubspecInfo?> _cache = <String, PubspecInfo?>{};

  /// Reads and caches `<workspace>/<dir>/pubspec.yaml`, or `null` if absent.
  PubspecInfo? pubspecAt(String dir) {
    final String normalized = _normalizeDir(dir);
    if (_cache.containsKey(normalized)) return _cache[normalized];
    final path = normalized.isEmpty
        ? '$workspace/pubspec.yaml'
        : '$workspace/$normalized/pubspec.yaml';
    final file = File(path);
    if (!file.existsSync()) {
      return _cache[normalized] = null;
    }
    return _cache[normalized] = parsePubspec(
      normalized,
      file.readAsStringSync(),
    );
  }

  /// Returns the config root directory (where `.dart_tool/package_config.json`
  /// belongs) for a Bazel package directory [bazelPackage], or `null` when no
  /// `pubspec.yaml` exists at or above [bazelPackage].
  ///
  /// When the nearest `pubspec.yaml` declares `resolution: workspace`, walks
  /// upward to the enclosing pub workspace root (the nearest ancestor
  /// `pubspec.yaml` declaring `workspace:`).
  String? configRootForPackageDir(String bazelPackage) {
    String? cur = _normalizeDir(bazelPackage);
    PubspecInfo? nearest;
    while (cur != null) {
      final PubspecInfo? info = pubspecAt(cur);
      if (info != null) {
        nearest = info;
        break;
      }
      cur = _parentDir(cur);
    }
    if (nearest == null) return null;
    if (!nearest.isWorkspaceMember) return nearest.dir;

    String? wsCur = _parentDir(nearest.dir);
    while (wsCur != null) {
      final PubspecInfo? candidate = pubspecAt(wsCur);
      if (candidate != null && candidate.workspaceGlobs.isNotEmpty) {
        return candidate.dir;
      }
      wsCur = _parentDir(wsCur);
    }
    return nearest.dir;
  }

  /// Returns all [PubspecInfo]s governed by [configRoot] (one entry for a
  /// standalone package, or root + member pubspecs for a pub workspace).
  List<PubspecInfo> membersOfConfigRoot(String configRoot) {
    final String normRoot = _normalizeDir(configRoot);
    final PubspecInfo? rootInfo = pubspecAt(normRoot);
    if (rootInfo == null) return const <PubspecInfo>[];
    if (rootInfo.workspaceGlobs.isEmpty) return <PubspecInfo>[rootInfo];

    final members = <String, PubspecInfo>{normRoot: rootInfo};
    for (final String pattern in rootInfo.workspaceGlobs) {
      for (final String memberDir in _expandWorkspacePattern(
        normRoot,
        pattern,
      )) {
        final PubspecInfo? info = pubspecAt(memberDir);
        if (info != null && info.isWorkspaceMember) {
          members[info.dir] = info;
        }
      }
    }
    final List<String> sortedDirs = members.keys.toList()..sort();
    return <PubspecInfo>[for (final d in sortedDirs) members[d]!];
  }

  /// Finds all directories containing `[toolDir]/state.json` under
  /// [workspace] (skipping `bazel-*` and `.git`).
  List<String> existingStateRoots({String toolDir = '.dart_tool/rules_dart'}) {
    final roots = <String>[];
    void visit(String rel) {
      final String dirPath = rel.isEmpty ? workspace : '$workspace/$rel';
      final dir = Directory(dirPath);
      if (!dir.existsSync()) return;
      if (File('$dirPath/$toolDir/state.json').existsSync()) {
        roots.add(rel);
      }
      for (final FileSystemEntity entity in dir.listSync(followLinks: false)) {
        if (entity is! Directory) continue;
        final String name = p.basename(entity.path);
        if (name == '.git' ||
            name == '.dart_tool' ||
            name.startsWith('bazel-')) {
          continue;
        }
        visit(rel.isEmpty ? name : '$rel/$name');
      }
    }

    visit('');
    roots.sort();
    return roots;
  }

  Iterable<String> _expandWorkspacePattern(String rootDir, String pattern) {
    final String clean = _normalizeDir(pattern);
    if (!clean.contains('*')) {
      return <String>[
        if (clean.isEmpty)
          rootDir
        else if (rootDir.isEmpty)
          clean
        else
          '$rootDir/$clean',
      ];
    }
    final List<String> segments = clean.split('/');
    final results = <String>[];
    void walk(String currentRel, int index) {
      if (index == segments.length) {
        results.add(currentRel);
        return;
      }
      final String seg = segments[index];
      final String abs = currentRel.isEmpty
          ? workspace
          : '$workspace/$currentRel';
      if (!Directory(abs).existsSync()) return;
      if (seg == '**') {
        walk(currentRel, index + 1);
        for (final FileSystemEntity entity in Directory(
          abs,
        ).listSync(followLinks: false)) {
          if (entity is! Directory) continue;
          final String name = p.basename(entity.path);
          if (name.startsWith('.') || name.startsWith('bazel-')) continue;
          final nextRel = currentRel.isEmpty ? name : '$currentRel/$name';
          walk(nextRel, index);
        }
        return;
      }
      if (!seg.contains('*')) {
        final nextRel = currentRel.isEmpty ? seg : '$currentRel/$seg';
        walk(nextRel, index + 1);
        return;
      }
      final regex = RegExp('^${RegExp.escape(seg).replaceAll(r'\*', '.*')}\$');
      for (final FileSystemEntity entity in Directory(
        abs,
      ).listSync(followLinks: false)) {
        if (entity is! Directory) continue;
        final String name = p.basename(entity.path);
        if (name.startsWith('.') || name.startsWith('bazel-')) continue;
        if (regex.hasMatch(name)) {
          final nextRel = currentRel.isEmpty ? name : '$currentRel/$name';
          walk(nextRel, index + 1);
        }
      }
    }

    walk(rootDir, 0);
    return results;
  }
}

String _normalizePosix(String path) => path.replaceAll(r'\', '/');

String _normalizeDir(String dir) {
  final parts = <String>[
    for (final String part in _normalizePosix(dir).split('/'))
      if (part.isNotEmpty && part != '.') part,
  ];
  return parts.join('/');
}

String? _parentDir(String dir) {
  if (dir.isEmpty) return null;
  final int slash = dir.lastIndexOf('/');
  return slash < 0 ? '' : dir.substring(0, slash);
}
