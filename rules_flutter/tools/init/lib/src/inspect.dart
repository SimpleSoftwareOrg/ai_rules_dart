/// Project and Bazel workspace inspection for `init`.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/src/init_support.dart' as shared;
import 'package:rules_flutter_init/src/platforms.dart';

export 'package:rules_flutter_init/src/init_support.dart'
    show FlutterPluginInfo, InitProjectException, PubspecInfo;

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

/// The kind of Flutter project discovered from its pubspec and layout.
enum FlutterProjectKind {
  /// A Flutter application with `lib/main.dart`.
  app,

  /// A Flutter package without `lib/main.dart`.
  package,

  /// A Flutter plugin declared by `flutter: plugin:`.
  plugin,

  /// An FFI plugin declared with `ffiPlugin: true`.
  ffiPlugin,

  /// An add-to-app Flutter module declared by `flutter: module:`.
  module,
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
    this.bazelIgnoreContent,
    this.pubspec = shared.PubspecInfo.empty,
    this.kind = FlutterProjectKind.app,
    this.exampleLayout,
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

  /// Contents of `workspaceRoot/.bazelignore`, or `null` if absent.
  final String? bazelIgnoreContent;

  /// Contents of `projectDir/analysis_options.yaml`, or `null` if absent.
  final String? analysisOptionsContent;

  /// Contents of `workspaceRoot/BUILD.bazel` (or `BUILD`), or `null` if absent.
  final String? rootBuildContent;

  /// Contents of `projectDir/BUILD.bazel` (or `BUILD`), or `null` if absent.
  /// Equal to [rootBuildContent] when [packagePrefix] is empty.
  final String? projectBuildContent;

  /// Parsed pubspec metadata.
  final shared.PubspecInfo pubspec;

  /// Detected Flutter project kind.
  final FlutterProjectKind kind;

  /// Layout of `example/` for a plugin project, when present.
  final ProjectLayout? exampleLayout;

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

/// Inspects [cwd] and any enclosing Bazel workspace, throwing
/// `InitProjectException` if `pubspec.yaml` is missing or if a legacy
/// `WORKSPACE`-only repository is found.
ProjectLayout inspectProject(
  String cwd, {
  List<String>? selectedPlatforms,
  String? workspaceRootOverride,
}) {
  final String projectDir = p.canonicalize(cwd);
  final pubspecFile = File(p.join(projectDir, 'pubspec.yaml'));
  if (!pubspecFile.existsSync()) {
    throw shared.InitProjectException(
      'No pubspec.yaml found in $projectDir. '
      'Run `bazel run @rules_flutter//tools/init` inside a Flutter project directory.',
    );
  }

  final shared.PubspecInfo pubspec = shared.parsePubspecFile(pubspecFile.path);

  final String workspaceRoot =
      workspaceRootOverride ?? shared.findWorkspaceRoot(projectDir);
  final String rel = shared.workspaceDisplayPath(projectDir, workspaceRoot);
  final packagePrefix = rel;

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

  final String? rootBuild = shared.readBuildFile(workspaceRoot);
  final String? projectBuild = packagePrefix.isEmpty
      ? rootBuild
      : shared.readBuildFile(projectDir);

  final String? metadataType = shared.readFlutterMetadataProjectType(
    p.join(projectDir, '.metadata'),
  );
  final FlutterProjectKind kind = _detectKind(
    pubspec,
    metadataType: metadataType,
    projectDir: projectDir,
  );

  final String? analysisOptions = shared.readIfExists(
    p.join(projectDir, 'analysis_options.yaml'),
  );

  final base = ProjectLayout(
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
    moduleBazelContent: shared.readIfExists(
      p.join(workspaceRoot, 'MODULE.bazel'),
    ),
    bazelVersionContent: shared.readIfExists(
      p.join(workspaceRoot, '.bazelversion'),
    ),
    bazelRcContent: shared.readIfExists(p.join(workspaceRoot, '.bazelrc')),
    gitignoreContent: shared.readIfExists(p.join(workspaceRoot, '.gitignore')),
    bazelIgnoreContent: shared.readIfExists(
      p.join(workspaceRoot, '.bazelignore'),
    ),
    analysisOptionsContent: analysisOptions,
    rootBuildContent: rootBuild,
    projectBuildContent: projectBuild,
    pubspec: pubspec,
    kind: kind,
  );

  if (kind == FlutterProjectKind.plugin ||
      kind == FlutterProjectKind.ffiPlugin) {
    final String exampleDir = p.join(projectDir, 'example');
    if (File(p.join(exampleDir, 'pubspec.yaml')).existsSync()) {
      return ProjectLayout(
        projectDir: base.projectDir,
        workspaceRoot: base.workspaceRoot,
        packagePrefix: base.packagePrefix,
        packageName: base.packageName,
        isPubWorkspaceRoot: base.isPubWorkspaceRoot,
        workspaceMembers: base.workspaceMembers,
        hasFlutterDependency: base.hasFlutterDependency,
        hasFlutterLints: base.hasFlutterLints,
        hasPubspecLock: base.hasPubspecLock,
        hasPluginsDependencies: base.hasPluginsDependencies,
        platforms: base.platforms,
        localPlatforms: base.localPlatforms,
        missingRequestedPlatforms: base.missingRequestedPlatforms,
        platformConfigs: base.platformConfigs,
        moduleBazelContent: base.moduleBazelContent,
        bazelVersionContent: base.bazelVersionContent,
        bazelRcContent: base.bazelRcContent,
        gitignoreContent: base.gitignoreContent,
        bazelIgnoreContent: base.bazelIgnoreContent,
        analysisOptionsContent: base.analysisOptionsContent,
        rootBuildContent: base.rootBuildContent,
        projectBuildContent: base.projectBuildContent,
        pubspec: base.pubspec,
        kind: base.kind,
        exampleLayout: inspectProject(
          exampleDir,
          selectedPlatforms: selectedPlatforms,
          workspaceRootOverride: workspaceRoot,
        ),
      );
    }
  }

  return base;
}

FlutterProjectKind _detectKind(
  shared.PubspecInfo pubspec, {
  required String? metadataType,
  required String projectDir,
}) {
  if (pubspec.isFlutterModule || metadataType == 'module') {
    return FlutterProjectKind.module;
  }
  final shared.FlutterPluginInfo plugin = pubspec.flutterPlugin;
  if (plugin.present) {
    return plugin.hasFfiPlugin
        ? FlutterProjectKind.ffiPlugin
        : FlutterProjectKind.plugin;
  }
  if (!File(p.join(projectDir, 'lib', 'main.dart')).existsSync()) {
    return FlutterProjectKind.package;
  }
  return FlutterProjectKind.app;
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
