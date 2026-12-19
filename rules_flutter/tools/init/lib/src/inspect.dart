/// Project and Bazel workspace inspection for `init`.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/src/platforms.dart';
import 'package:yaml/yaml.dart';

/// Platform folder names scanned in a Flutter project.
const List<String> knownPlatforms = <String>[
  'android',
  'ios',
  'macos',
  'linux',
  'windows',
  'web',
];

/// Platform folders that require an extra repository in `use_repo(flutter, ...)`.
const Map<String, String> platformUseRepos = <String, String>{
  'ios': 'flutter_ios_engine',
  'macos': 'flutter_macos_engine',
  'web': 'flutter_web_sdk',
};

/// Error raised when a project cannot be initialized (for example `WORKSPACE`-only).
class InitProjectException implements Exception {
  /// Creates an [InitProjectException].
  const InitProjectException(this.message);

  /// Actionable diagnostic message.
  final String message;
}

/// Discovered layout of the Flutter project and its enclosing Bazel workspace.
class ProjectLayout {
  /// Creates a [ProjectLayout].
  const ProjectLayout({
    required this.projectDir,
    required this.workspaceRoot,
    required this.packagePrefix,
    required this.packageName,
    required this.isPubWorkspaceRoot,
    required this.workspaceMembers,
    required this.hasFlutterDependency,
    required this.hasFlutterLints,
    required this.hasPubspecLock,
    required this.hasPluginsDependencies,
    required this.platforms,
    required this.localPlatforms,
    required this.missingRequestedPlatforms,
    required this.platformConfigs,
    required this.moduleBazelContent,
    required this.bazelVersionContent,
    required this.bazelRcContent,
    required this.gitignoreContent,
    required this.analysisOptionsContent,
    required this.rootBuildContent,
    required this.projectBuildContent,
  });

  /// Canonical path of the Flutter project directory containing `pubspec.yaml`.
  final String projectDir;

  /// Canonical path of the Bazel workspace root (`MODULE.bazel` location).
  final String workspaceRoot;

  /// POSIX Bazel package path from [workspaceRoot] to [projectDir], or `''` at root.
  final String packagePrefix;

  /// Package `name:` declared in `pubspec.yaml`.
  final String packageName;

  /// Whether `pubspec.yaml` declares a non-empty Dart `workspace:` list.
  final bool isPubWorkspaceRoot;

  /// Relative POSIX paths declared in `pubspec.yaml` `workspace:` entries.
  final List<String> workspaceMembers;

  /// Whether `dependencies` or `dev_dependencies` references `sdk: flutter`.
  final bool hasFlutterDependency;

  /// Whether `dev_dependencies` declares `flutter_lints`.
  final bool hasFlutterLints;

  /// Whether `pubspec.lock` already exists in [projectDir].
  final bool hasPubspecLock;

  /// Whether `.flutter-plugins-dependencies` exists in [projectDir].
  final bool hasPluginsDependencies;

  /// Sorted platform directory names discovered (`android`, `ios`, `macos`, ...).
  final List<String> platforms;

  /// Active platform directory names present directly in [projectDir].
  final List<String> localPlatforms;

  /// Platform names explicitly passed via `--platforms` whose folders are absent.
  final List<String> missingRequestedPlatforms;

  /// Inspected configuration metadata for [localPlatforms].
  final PlatformConfigs platformConfigs;

  /// Contents of `workspaceRoot/MODULE.bazel`, or `null` if absent.
  final String? moduleBazelContent;

  /// Contents of `workspaceRoot/.bazelversion`, or `null` if absent.
  final String? bazelVersionContent;

  /// Contents of `workspaceRoot/.bazelrc`, or `null` if absent.
  final String? bazelRcContent;

  /// Contents of `workspaceRoot/.gitignore`, or `null` if absent.
  final String? gitignoreContent;

  /// Contents of `projectDir/analysis_options.yaml`, or `null` if absent.
  final String? analysisOptionsContent;

  /// Contents of `workspaceRoot/BUILD.bazel` (or `BUILD`), or `null` if absent.
  final String? rootBuildContent;

  /// Contents of `projectDir/BUILD.bazel` (or `BUILD`), or `null` if absent.
  /// Equal to [rootBuildContent] when [packagePrefix] is empty.
  final String? projectBuildContent;

  /// Whether the project is in a subfolder inside an enclosing Bazel workspace.
  bool get isSubfolder => packagePrefix.isNotEmpty;

  /// Bazel label of `pubspec.lock` relative to [workspaceRoot].
  String get lockLabel =>
      isSubfolder ? '//$packagePrefix:pubspec.lock' : '//:pubspec.lock';

  /// Engine repositories needed in `use_repo(flutter, ...)` for [platforms].
  List<String> get requiredPlatformRepos {
    final repos = <String>[
      for (final String platform in platforms)
        if (platformUseRepos.containsKey(platform)) platformUseRepos[platform]!,
    ]..sort();
    return repos;
  }
}

/// Inspects [cwd] and any enclosing Bazel workspace, throwing [InitProjectException]
/// if `pubspec.yaml` is missing or if a legacy `WORKSPACE`-only repository is found.
ProjectLayout inspectProject(String cwd, {List<String>? selectedPlatforms}) {
  final String projectDir = p.canonicalize(cwd);
  final pubspecFile = File(p.join(projectDir, 'pubspec.yaml'));
  if (!pubspecFile.existsSync()) {
    throw InitProjectException(
      'No pubspec.yaml found in $projectDir. '
      'Run `bazel run @rules_flutter//tools/init` inside a Flutter project directory.',
    );
  }

  final _ParsedPubspec pubspec = _parsePubspec(
    pubspecFile.readAsStringSync(),
    pubspecFile.path,
  );

  final String workspaceRoot = _findWorkspaceRoot(projectDir);
  final String rel = p.posix.normalize(
    p.posix.joinAll(p.split(p.relative(projectDir, from: workspaceRoot))),
  );
  final packagePrefix = rel == '.' ? '' : rel;

  final List<String> discoveredPlatforms = _discoverPlatforms(
    projectDir,
    workspaceMembers: pubspec.workspaceMembers,
  );
  final discoveredLocal = <String>[
    for (final String platform in knownPlatforms)
      if (Directory(p.join(projectDir, platform)).existsSync()) platform,
  ]..sort();

  final List<String> activePlatforms = selectedPlatforms == null
      ? discoveredPlatforms
      : discoveredPlatforms
            .where((String p) => selectedPlatforms.contains(p))
            .toList();
  final List<String> activeLocal = selectedPlatforms == null
      ? discoveredLocal
      : discoveredLocal
            .where((String p) => selectedPlatforms.contains(p))
            .toList();
  final missingRequested = selectedPlatforms == null
      ? const <String>[]
      : <String>[
          for (final String requested in selectedPlatforms)
            if (!discoveredPlatforms.contains(requested)) requested,
        ];

  final String? rootBuild = _readBuildFile(workspaceRoot);
  final String? projectBuild = packagePrefix.isEmpty
      ? rootBuild
      : _readBuildFile(projectDir);

  return ProjectLayout(
    projectDir: projectDir,
    workspaceRoot: workspaceRoot,
    packagePrefix: packagePrefix,
    packageName: pubspec.name,
    isPubWorkspaceRoot: pubspec.workspaceMembers.isNotEmpty,
    workspaceMembers: pubspec.workspaceMembers,
    hasFlutterDependency: pubspec.hasFlutterDependency,
    hasFlutterLints: pubspec.hasFlutterLints,
    hasPubspecLock: File(p.join(projectDir, 'pubspec.lock')).existsSync(),
    hasPluginsDependencies: File(
      p.join(projectDir, '.flutter-plugins-dependencies'),
    ).existsSync(),
    platforms: activePlatforms,
    localPlatforms: activeLocal,
    missingRequestedPlatforms: missingRequested,
    platformConfigs: inspectPlatforms(projectDir, activeLocal),
    moduleBazelContent: _readIfExists(p.join(workspaceRoot, 'MODULE.bazel')),
    bazelVersionContent: _readIfExists(p.join(workspaceRoot, '.bazelversion')),
    bazelRcContent: _readIfExists(p.join(workspaceRoot, '.bazelrc')),
    gitignoreContent: _readIfExists(p.join(workspaceRoot, '.gitignore')),
    analysisOptionsContent: _readIfExists(
      p.join(projectDir, 'analysis_options.yaml'),
    ),
    rootBuildContent: rootBuild,
    projectBuildContent: projectBuild,
  );
}

class _ParsedPubspec {
  const _ParsedPubspec({
    required this.name,
    required this.workspaceMembers,
    required this.hasFlutterDependency,
    required this.hasFlutterLints,
  });

  final String name;
  final List<String> workspaceMembers;
  final bool hasFlutterDependency;
  final bool hasFlutterLints;
}

_ParsedPubspec _parsePubspec(String content, String path) {
  final Object? doc;
  try {
    doc = loadYaml(content);
  } on YamlException catch (e) {
    throw InitProjectException('Failed to parse $path: ${e.message}');
  }
  if (doc is! YamlMap) {
    throw InitProjectException('Expected a YAML mapping in $path.');
  }

  final Object? rawName = doc['name'];
  if (rawName is! String || rawName.trim().isEmpty) {
    throw InitProjectException('Missing `name:` in $path.');
  }

  final workspaceMembers = <String>[];
  final Object? rawWorkspace = doc['workspace'];
  if (rawWorkspace is YamlList) {
    for (final Object? entry in rawWorkspace) {
      if (entry is String && entry.trim().isNotEmpty) {
        workspaceMembers.add(entry.trim());
      }
    }
  }

  final bool hasFlutter =
      _hasSdkFlutter(doc['dependencies']) ||
      _hasSdkFlutter(doc['dev_dependencies']);

  final Object? devDeps = doc['dev_dependencies'];
  final bool hasLints =
      devDeps is YamlMap && devDeps.containsKey('flutter_lints');

  return _ParsedPubspec(
    name: rawName.trim(),
    workspaceMembers: workspaceMembers,
    hasFlutterDependency: hasFlutter,
    hasFlutterLints: hasLints,
  );
}

bool _hasSdkFlutter(Object? deps) {
  if (deps is! YamlMap) return false;
  final Object? flutter = deps['flutter'];
  return flutter is YamlMap && flutter['sdk'] == 'flutter';
}

String _findWorkspaceRoot(String projectDir) {
  var dir = Directory(projectDir);
  while (true) {
    final bool hasModule = File(p.join(dir.path, 'MODULE.bazel')).existsSync();
    if (hasModule) {
      return dir.path;
    }

    final String? legacyWorkspace = _legacyWorkspaceFile(dir.path);
    if (legacyWorkspace != null) {
      throw InitProjectException(
        'Refusing to initialize a legacy WORKSPACE-only repository '
        '($legacyWorkspace found without MODULE.bazel). '
        'rules_flutter requires Bzlmod (MODULE.bazel). Migrate the workspace '
        'to MODULE.bazel or remove the empty WORKSPACE file first.',
      );
    }

    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      break;
    }
    dir = parent;
  }
  return projectDir;
}

String? _legacyWorkspaceFile(String dirPath) {
  for (final name in const <String>['WORKSPACE.bazel', 'WORKSPACE']) {
    final candidate = File(p.join(dirPath, name));
    if (candidate.existsSync()) {
      return candidate.path;
    }
  }
  return null;
}

List<String> _discoverPlatforms(
  String projectDir, {
  required List<String> workspaceMembers,
}) {
  final found = <String>{};
  final roots = <String>[projectDir];
  for (final member in workspaceMembers) {
    if (member.endsWith('/*')) {
      final parent = Directory(
        p.join(projectDir, member.substring(0, member.length - 2)),
      );
      if (parent.existsSync()) {
        for (final FileSystemEntity entity in parent.listSync()) {
          if (entity is Directory) roots.add(entity.path);
        }
      }
    } else {
      roots.add(p.join(projectDir, member));
    }
  }
  for (final root in roots) {
    for (final String platform in knownPlatforms) {
      if (Directory(p.join(root, platform)).existsSync()) {
        found.add(platform);
      }
    }
  }
  return found.toList()..sort();
}

String? _readIfExists(String path) {
  final file = File(path);
  return file.existsSync() ? file.readAsStringSync() : null;
}

String? _readBuildFile(String dirPath) {
  return _readIfExists(p.join(dirPath, 'BUILD.bazel')) ??
      _readIfExists(p.join(dirPath, 'BUILD'));
}
