/// File planning, existing-file inspection, and diff rendering for `init`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/src/init_support.dart'
    show
        ExistingFileAddition,
        PlannedFileCreate,
        defaultFlutterVersion,
        defaultGazelleVersion,
        defaultRulesDartVersion,
        defaultRulesKotlinVersion;
import 'package:rules_flutter_init/src/init_support.dart' as shared;
import 'package:rules_flutter_init/src/inspect.dart';
import 'package:rules_flutter_init/src/platforms.dart';
import 'package:rules_flutter_init/src/targets.dart';

export 'package:rules_flutter_init/src/init_support.dart'
    show
        ExistingFileAddition,
        PlannedFileCreate,
        defaultBazelVersion,
        defaultFlutterVersion,
        defaultGazelleVersion,
        defaultRulesDartVersion,
        defaultRulesKotlinVersion,
        formatCreateDiff;

/// Complete non-mutating plan computed from a [ProjectLayout].
class InitPlan {
  /// Creates an [InitPlan].
  const InitPlan({
    required this.creates,
    required this.additions,
    required this.hubName,
    required this.moduleCreatedFromTemplate,
    required this.canRunPubGet,
    required this.gazellePreconditionsMet,
    required this.gazelleTargetLabel,
    required this.needsManualGazelleRun,
    required this.warnings,
    required this.notes,
    required this.pinCommands,
    required this.buildCommands,
    required this.hasTests,
    required this.hasFastTestsConfig,
  });

  /// New files to write (never includes files that already exist).
  final List<PlannedFileCreate> creates;

  /// Snippets to print for existing files without modifying them.
  final List<ExistingFileAddition> additions;

  /// Resolved `flutter.pub` hub name (`deps` or `<pkg>_deps`).
  final String hubName;

  /// Whether `MODULE.bazel` did not exist and is created from template.
  final bool moduleCreatedFromTemplate;

  /// Whether `bazel run <rules>//flutter:pub -- get` can execute right away.
  final bool canRunPubGet;

  /// Whether existing `MODULE.bazel` and `BUILD.bazel` already satisfy `gazelle`.
  final bool gazellePreconditionsMet;

  /// Root `gazelle` target label (always `//:gazelle`).
  final String gazelleTargetLabel;

  /// Whether `BUILD.bazel` uses Gazelle and user still needs to run it later.
  final bool needsManualGazelleRun;

  /// Actionable warnings or notes discovered while inspecting platform files.
  final List<String> warnings;

  /// Informational notes about unsupported or deferred setup.
  final List<String> notes;

  /// Pin target labels (`//:android_pin`, `//:swiftpm_pin`, ...) to run next.
  final List<String> pinCommands;

  /// Platform build arguments (`//:<app>_linux`, `-c dbg ... //:<app>_ios`, ...).
  final List<String> buildCommands;

  /// Whether the project has at least one `test/**/*_test.dart` file.
  final bool hasTests;

  /// Whether the created `.bazelrc` has the `fast_tests` config.
  final bool hasFastTestsConfig;
}

const _fastTestsConfig =
    '# Faster widget tests on Linux and macOS: `bazel test --config=fast_tests //...`.\n'
    '# With few test files the first build takes 2 to 8 s longer; with 100 it was\n'
    '# 30 s shorter. Each running test needs 100 to 175 MB more memory.\n'
    'build:fast_tests --@rules_flutter//flutter:test_snapshot_kind=compiled\n'
    '# To have it always on this machine, put `build --config=fast_tests` in .bazelrc.user.\n'
    '\n';

/// Computes the [InitPlan] for [layout] without writing any files.
InitPlan buildInitPlan(ProjectLayout layout) {
  final creates = <PlannedFileCreate>[];
  final additions = <ExistingFileAddition>[];

  final _ModuleInspection moduleInfo = _inspectModuleBazel(layout);
  final moduleCreated = layout.moduleBazelContent == null;

  if (moduleCreated) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, 'MODULE.bazel'),
        displayPath: 'MODULE.bazel',
        content: _renderNewModuleBazel(layout),
      ),
    );
  } else if (moduleInfo.missingSnippet.isNotEmpty) {
    additions.add(
      ExistingFileAddition(
        displayPath: 'MODULE.bazel',
        reason: moduleInfo.missingSummary,
        snippet: moduleInfo.missingSnippet,
      ),
    );
  }

  shared.planBazelVersion(
    layout.workspaceRoot,
    existing: layout.bazelVersionContent,
    creates: creates,
    additions: additions,
  );
  // The config's label resolves only in a project that calls the module
  // `rules_flutter`.
  final bool hasFastTestsConfig =
      layout.bazelRcContent == null && moduleInfo.usesDefaultRepoName;
  shared.planBazelRc(
    layout.workspaceRoot,
    existing: layout.bazelRcContent,
    defaultContent:
        '# Windows only: lets Bazel create real symlinks instead of copies.\n'
        'startup --windows_enable_symlinks\n'
        '\n'
        '${hasFastTestsConfig ? _fastTestsConfig : ''}'
        '# Optional local overrides (ignored if missing).\n'
        'try-import %workspace%/.bazelrc.user\n',
    requiredLines: const <String>['startup --windows_enable_symlinks'],
    reason: 'Windows builds need real symlinks enabled in .bazelrc.',
    creates: creates,
    additions: additions,
  );
  shared.planGitignore(
    layout.workspaceRoot,
    existing: layout.gitignoreContent,
    bazelRcContent: layout.bazelRcContent,
    creates: creates,
    additions: additions,
  );
  final bool isPluginKind =
      layout.kind == FlutterProjectKind.plugin ||
      layout.kind == FlutterProjectKind.ffiPlugin;
  if (isPluginKind && layout.exampleLayout != null) {
    shared.planBazelIgnore(
      layout.workspaceRoot,
      existing: layout.bazelIgnoreContent,
      entries: <String>[
        '# The example app is not built until https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1501',
        layout.exampleLayout!.packagePrefix,
      ],
      creates: creates,
      additions: additions,
    );
  }
  shared.planAnalysisOptions(
    projectDir: layout.projectDir,
    displayPath: layout.isSubfolder
        ? '${layout.packagePrefix}/analysis_options.yaml'
        : 'analysis_options.yaml',
    existing: layout.analysisOptionsContent,
    includeLine: layout.hasFlutterLints
        ? 'include: package:flutter_lints/flutter.yaml'
        : null,
    creates: creates,
    additions: additions,
  );
  final String? existingProjectBuildStripped =
      layout.projectBuildContent == null
      ? null
      : shared.stripStarlarkComments(layout.projectBuildContent!);
  final isAppKind = layout.kind == FlutterProjectKind.app;
  final PlatformTargetsPlan platformTargets = isAppKind
      ? planPlatformTargets(
          layout,
          existingBuildStripped: existingProjectBuildStripped,
        )
      : const PlatformTargetsPlan(
          loads: <String, List<String>>{},
          blocks: <String>[],
          warnings: <String>[],
          pinCommands: <String>[],
          buildCommands: <String>[],
        );

  final _KindTargets kindTargets = _planKindTargets(
    layout,
    hubName: moduleInfo.hubName,
    existingStripped: existingProjectBuildStripped,
  );
  final warnings = <String>[
    ...platformTargets.warnings,
    ...kindTargets.warnings,
  ];
  final notes = <String>[
    if ((layout.kind == FlutterProjectKind.plugin ||
            layout.kind == FlutterProjectKind.ffiPlugin) &&
        layout.exampleLayout != null)
      'the example app is not wired yet, see https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1501.',
  ];
  final pinCommands = <String>[...platformTargets.pinCommands];
  final buildCommands = <String>[...platformTargets.buildCommands];

  final bool rootBuildHasGazelle = _planBuildFiles(
    layout,
    hubName: moduleInfo.hubName,
    platformTargets: platformTargets,
    kindTargets: kindTargets,
    creates: creates,
    additions: additions,
  );

  final bool canRunPubGet =
      !layout.hasPubspecLock &&
      !moduleCreated &&
      moduleInfo.hasRulesFlutterDep &&
      moduleInfo.hasFlutterExtension &&
      moduleInfo.hasFlutterToolchains;

  final bool gazellePreconditionsMet =
      !moduleCreated && moduleInfo.readyForGazelle && rootBuildHasGazelle;

  final bool hasTests = _dartTestFiles(layout.projectDir).isNotEmpty;

  final bool needsManualGazelleRun =
      !gazellePreconditionsMet &&
      (creates.any(
            (PlannedFileCreate f) => f.displayPath.endsWith('BUILD.bazel'),
          ) ||
          additions.any(
            (ExistingFileAddition a) => a.displayPath.endsWith('BUILD.bazel'),
          ) ||
          rootBuildHasGazelle);

  return InitPlan(
    creates: creates,
    additions: additions,
    hubName: moduleInfo.hubName,
    moduleCreatedFromTemplate: moduleCreated,
    canRunPubGet: canRunPubGet,
    gazellePreconditionsMet: gazellePreconditionsMet,
    gazelleTargetLabel: '//:gazelle',
    needsManualGazelleRun: needsManualGazelleRun,
    warnings: warnings,
    notes: notes,
    pinCommands: pinCommands,
    buildCommands: buildCommands,
    hasTests: hasTests,
    hasFastTestsConfig: hasFastTestsConfig,
  );
}

bool _planBuildFiles(
  ProjectLayout layout, {
  required String hubName,
  required PlatformTargetsPlan platformTargets,
  required _KindTargets kindTargets,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final String? rootBuild = layout.rootBuildContent;
  final bool rootBuildHasGazelle;

  if (rootBuild == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, 'BUILD.bazel'),
        displayPath: 'BUILD.bazel',
        content: _renderRootBuildBazel(
          hubName: hubName,
          exportRootLock: !layout.isSubfolder,
          platformTargets: layout.isSubfolder ? null : platformTargets,
          kindTargets: layout.isSubfolder ? null : kindTargets,
        ),
      ),
    );
    rootBuildHasGazelle = true;
  } else {
    final String stripped = shared.stripStarlarkComments(rootBuild);
    final bool hasDirective = shared.hasFlutterRulesDirective(rootBuild);
    final bool hasGazelleRule = RegExp(r'\bgazelle\s*\(').hasMatch(stripped);
    final bool needsExports =
        !layout.isSubfolder && !shared.exportsLockFile(stripped);

    rootBuildHasGazelle = hasDirective && hasGazelleRule;

    final missingParts = <String>[];
    if (!hasDirective) {
      missingParts.add('# gazelle:dart_flutter_rules on');
    }
    if (needsExports) {
      missingParts.add('exports_files(["pubspec.lock"])');
    }
    if (!hasGazelleRule) {
      missingParts.add(
        'load("@gazelle//:def.bzl", "gazelle", "gazelle_binary")\n\n'
        'gazelle_binary(\n'
        '    name = "gazelle_bin",\n'
        '    languages = ["@rules_dart//gazelle/dart"],\n'
        '    tags = ["manual"],\n'
        ')\n\n'
        'gazelle(\n'
        '    name = "gazelle",\n'
        '    data = ["@$hubName//flutter:plugins.json"],\n'
        '    gazelle = "gazelle_bin",\n'
        '    tags = ["manual"],\n'
        ')',
      );
    }
    if (!layout.isSubfolder && kindTargets.blocks.isNotEmpty) {
      missingParts.add(
        kindTargets.renderSnippet(existingStripped: stripped).trimRight(),
      );
    }
    if (!layout.isSubfolder && platformTargets.blocks.isNotEmpty) {
      missingParts.add(
        platformTargets.renderSnippet(existingStripped: stripped).trimRight(),
      );
    }
    if (missingParts.isNotEmpty) {
      additions.add(
        ExistingFileAddition(
          displayPath: 'BUILD.bazel',
          reason:
              'Configure Gazelle and Flutter platform targets in BUILD.bazel.',
          snippet: missingParts.join('\n\n'),
        ),
      );
    }
  }

  if (layout.isSubfolder) {
    final subBuildPath = '${layout.packagePrefix}/BUILD.bazel';
    final String? subBuild = layout.projectBuildContent;
    final nonDefaultHub = hubName != 'deps';
    if (subBuild == null) {
      final buffer = StringBuffer();
      final loads = <String, Set<String>>{
        for (final MapEntry<String, List<String>> e
            in platformTargets.loads.entries)
          e.key: e.value.toSet(),
        for (final MapEntry<String, Set<String>> e in kindTargets.loads.entries)
          e.key: e.value,
      };
      final List<String> sortedLabels = loads.keys.toList()..sort();
      for (final label in sortedLabels) {
        final String args = loads[label]!.map((String s) => '"$s"').join(', ');
        buffer.writeln('load("$label", $args)');
      }
      if (sortedLabels.isNotEmpty) buffer.writeln();
      buffer.writeln('# gazelle:dart_flutter_rules on');
      if (nonDefaultHub) {
        buffer.writeln('# gazelle:dart_pub_deps_repo $hubName');
      }
      buffer.writeln();
      buffer.writeln('exports_files(["pubspec.lock"])');
      for (final block in <String>[
        ...kindTargets.blocks,
        ...platformTargets.blocks,
      ]) {
        buffer.writeln();
        buffer.write(block);
        if (!block.endsWith('\n')) buffer.writeln();
      }
      creates.add(
        PlannedFileCreate(
          absolutePath: p.join(layout.projectDir, 'BUILD.bazel'),
          displayPath: subBuildPath,
          content: buffer.toString(),
        ),
      );
    } else {
      final String strippedSub = shared.stripStarlarkComments(subBuild);
      final parts = <String>[];
      if (!shared.hasFlutterRulesDirective(subBuild)) {
        parts.add('# gazelle:dart_flutter_rules on');
      }
      if (nonDefaultHub && !subBuild.contains('gazelle:dart_pub_deps_repo')) {
        parts.add('# gazelle:dart_pub_deps_repo $hubName');
      }
      if (!shared.exportsLockFile(strippedSub)) {
        parts.add('exports_files(["pubspec.lock"])');
      }
      if (kindTargets.blocks.isNotEmpty) {
        parts.add(
          kindTargets.renderSnippet(existingStripped: strippedSub).trimRight(),
        );
      }
      if (platformTargets.blocks.isNotEmpty) {
        parts.add(
          platformTargets
              .renderSnippet(existingStripped: strippedSub)
              .trimRight(),
        );
      }
      if (parts.isNotEmpty) {
        additions.add(
          ExistingFileAddition(
            displayPath: subBuildPath,
            reason: 'Expose pubspec.lock, Gazelle directives, and platform targets for this subproject.',
            snippet: parts.join('\n\n'),
          ),
        );
      }
    }
  }

  return rootBuildHasGazelle;
}

String _renderRootBuildBazel({
  required String hubName,
  required bool exportRootLock,
  PlatformTargetsPlan? platformTargets,
  _KindTargets? kindTargets,
}) {
  final buffer = StringBuffer();
  final loads = <String, Set<String>>{
    '@gazelle//:def.bzl': <String>{'gazelle', 'gazelle_binary'},
    if (platformTargets != null)
      for (final MapEntry<String, List<String>> e
          in platformTargets.loads.entries)
        e.key: e.value.toSet(),
    if (kindTargets != null)
      for (final MapEntry<String, Set<String>> e in kindTargets.loads.entries)
        e.key: e.value,
  };
  final List<String> sortedLabels = loads.keys.toList()..sort();
  for (final label in sortedLabels) {
    final List<String> symbols = loads[label]!.toList()..sort();
    final String args = symbols.map((String s) => '"$s"').join(', ');
    buffer.writeln('load("$label", $args)');
  }
  buffer.writeln();
  buffer.writeln('# gazelle:dart_flutter_rules on');
  buffer.writeln();
  if (exportRootLock) {
    buffer.writeln('exports_files(["pubspec.lock"])');
    buffer.writeln();
  }
  buffer.writeln('gazelle_binary(');
  buffer.writeln('    name = "gazelle_bin",');
  buffer.writeln('    languages = ["@rules_dart//gazelle/dart"],');
  buffer.writeln('    tags = ["manual"],');
  buffer.writeln(')');
  buffer.writeln();
  buffer.writeln('gazelle(');
  buffer.writeln('    name = "gazelle",');
  buffer.writeln('    data = ["@$hubName//flutter:plugins.json"],');
  buffer.writeln('    gazelle = "gazelle_bin",');
  buffer.writeln('    tags = ["manual"],');
  buffer.writeln(')');
  if (kindTargets != null) {
    for (final String block in kindTargets.blocks) {
      buffer.writeln();
      buffer.write(block);
      if (!block.endsWith('\n')) buffer.writeln();
    }
  }
  if (platformTargets != null) {
    for (final String block in platformTargets.blocks) {
      buffer.writeln();
      buffer.write(block);
      if (!block.endsWith('\n')) buffer.writeln();
    }
  }
  return buffer.toString();
}

class _KindTargets {
  final Map<String, Set<String>> loads = <String, Set<String>>{};
  final List<String> blocks = <String>[];
  final List<String> warnings = <String>[];

  void addLoad(String bzl, String symbol) {
    loads.putIfAbsent(bzl, () => <String>{}).add(symbol);
  }

  String renderSnippet({String? existingStripped}) {
    final buffer = StringBuffer();
    final String existing = existingStripped ?? '';
    final List<String> sortedLabels = loads.keys.toList()..sort();
    var wroteLoads = false;
    for (final label in sortedLabels) {
      final List<String> symbols =
          loads[label]!
              .where((String sym) => !_isSymbolLoaded(existing, label, sym))
              .toList()
            ..sort();
      if (symbols.isEmpty) continue;
      final String args = symbols.map((String s) => '"$s"').join(', ');
      buffer.writeln('load("$label", $args)');
      wroteLoads = true;
    }
    if (wroteLoads && blocks.isNotEmpty) {
      buffer.writeln();
    }
    for (var i = 0; i < blocks.length; i++) {
      if (i > 0) buffer.writeln();
      buffer.write(blocks[i]);
      if (!blocks[i].endsWith('\n')) buffer.writeln();
    }
    return buffer.toString();
  }
}

bool _isLintPackage(String name) =>
    name == 'flutter_lints' || name == 'lints' || name == 'very_good_analysis';

bool _hasNamedRule(String stripped, String ruleName, String targetName) {
  for (final Match m in RegExp(
    '\\b${RegExp.escape(ruleName)}\\s*\\(',
  ).allMatches(stripped)) {
    final String? body = shared.balancedParenBody(stripped, m.end - 1);
    if (body == null) continue;
    final Match? nameMatch = RegExp(
      r'name\s*=\s*["\x27]([^"\x27]+)["\x27]',
    ).firstMatch(body);
    if (nameMatch?.group(1) == targetName) return true;
  }
  return false;
}

bool _isSymbolLoaded(String stripped, String bzlLabel, String symbol) {
  for (final Match m in RegExp(r'\bload\s*\(').allMatches(stripped)) {
    final String? body = shared.balancedParenBody(stripped, m.end - 1);
    if (body == null) continue;
    final literals = <String>[
      for (final Match s in RegExp(
        r'["\x27]([^"\x27]+)["\x27]',
      ).allMatches(body))
        s.group(1)!,
    ];
    if (literals.isNotEmpty &&
        literals.first == bzlLabel &&
        literals.skip(1).contains(symbol)) {
      return true;
    }
  }
  return false;
}

String? _dependencyLabel(
  ProjectLayout layout,
  shared.PubspecDependency dep,
  String hubName,
) {
  if (_isLintPackage(dep.name)) return null;
  if (dep.path != null) {
    final String resolved = p.canonicalize(p.join(layout.projectDir, dep.path));
    final String rel = shared.workspaceDisplayPath(
      resolved,
      layout.workspaceRoot,
    );
    if (rel == '..' || rel.startsWith('../')) return null;
    return rel.isEmpty ? '//:${dep.name}' : '//$rel:${dep.name}';
  }
  if (dep.sdk != null && !dep.isFlutterSdk) return null;
  return '@$hubName//:${dep.name}';
}

List<String> _dependencyLabels(
  ProjectLayout layout,
  String hubName, {
  required bool includeDev,
}) {
  final names = <String>{
    ...layout.pubspec.dependencies.keys,
    if (includeDev) ...layout.pubspec.devDependencies.keys,
  };
  final labels = <String>{};
  for (final name in names) {
    final shared.PubspecDependency? dep =
        layout.pubspec.dependencies[name] ??
        layout.pubspec.devDependencies[name];
    if (dep == null) continue;
    final String? label = _dependencyLabel(layout, dep, hubName);
    if (label != null) labels.add(label);
  }
  return labels.toList()..sort();
}

List<String> _dartTestFiles(String projectDir) {
  final testDir = Directory(p.join(projectDir, 'test'));
  if (!testDir.existsSync()) return const <String>[];
  final files = <String>[];
  for (final FileSystemEntity entity in testDir.listSync(recursive: true)) {
    if (entity is! File) continue;
    if (!entity.path.endsWith('_test.dart')) continue;
    final String rel = shared.workspaceDisplayPath(entity.path, projectDir);
    files.add(rel);
  }
  files.sort();
  return files;
}

List<String> _filesWithExtensions(
  String projectDir,
  String folder,
  Set<String> extensions, {
  Set<String> excludeDirectories = const <String>{},
}) {
  final dir = Directory(p.join(projectDir, folder));
  if (!dir.existsSync()) return const <String>[];
  final files = <String>[];
  for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
    if (entity is! File) continue;
    final String rel = shared.workspaceDisplayPath(entity.path, projectDir);
    final List<String> parts = rel.split('/');
    if (parts.any(excludeDirectories.contains)) continue;
    final String name = parts.last;
    final bool matches = extensions.any(name.endsWith);
    if (matches) files.add(rel);
  }
  files.sort();
  return files;
}

String _starlarkList(List<String> values, {String indent = '    '}) {
  final buffer = StringBuffer();
  for (final value in values) {
    buffer.writeln('$indent"${shared.escapeStarlarkString(value)}",');
  }
  return buffer.toString();
}

String? _mostCommonNonEmpty(Iterable<String?> values) {
  final counts = <String, int>{};
  for (final value in values) {
    if (value == null || value.isEmpty) continue;
    counts[value] = (counts[value] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;
  var best = '';
  var bestCount = -1;
  final List<String> sorted = counts.keys.toList()..sort();
  for (final key in sorted) {
    if (counts[key]! > bestCount) {
      best = key;
      bestCount = counts[key]!;
    }
  }
  return best;
}

_KindTargets _planKindTargets(
  ProjectLayout layout, {
  required String hubName,
  String? existingStripped,
}) {
  final targets = _KindTargets();
  if (layout.kind == FlutterProjectKind.app ||
      layout.kind == FlutterProjectKind.module) {
    return targets;
  }
  final String existing = existingStripped ?? '';
  final String pkg = shared.sanitizeIdentifier(
    layout.packageName,
    fallback: 'flutter_package',
  );

  if (layout.kind == FlutterProjectKind.package) {
    final List<String> libraryDeps = _dependencyLabels(
      layout,
      hubName,
      includeDev: false,
    );
    if (!_hasNamedRule(existing, 'flutter_library', pkg)) {
      targets.addLoad('@rules_flutter//flutter:defs.bzl', 'flutter_library');
      final buffer = StringBuffer();
      buffer.writeln('flutter_library(');
      buffer.writeln('    name = "$pkg",');
      buffer.writeln(
        '    package_name = "${shared.escapeStarlarkString(layout.packageName)}",',
      );
      buffer.writeln('    srcs = glob(["lib/**/*.dart"]),');
      if (libraryDeps.isNotEmpty) {
        buffer.writeln('    deps = [');
        buffer.write(_starlarkList(libraryDeps, indent: '        '));
        buffer.writeln('    ],');
      }
      buffer.writeln(')');
      targets.blocks.add(buffer.toString());
    }
    _addDartTests(
      targets,
      layout,
      pkg: pkg,
      hubName: hubName,
      existing: existing,
    );
    return targets;
  }

  // Plugin and FFI plugin.
  final shared.FlutterPluginInfo plugin = layout.pubspec.flutterPlugin;
  final isFfi = layout.kind == FlutterProjectKind.ffiPlugin;
  final pluginTarget = pkg;
  final List<String> pluginDeps = _dependencyLabels(
    layout,
    hubName,
    includeDev: false,
  );
  final List<String> platforms = plugin.platformNames;
  final String? pluginClass = _mostCommonNonEmpty(
    platforms.map((String p) => plugin.platforms[p]?['pluginClass'] as String?),
  );
  final String? dartPluginClass = _mostCommonNonEmpty(
    platforms.map(
      (String p) => plugin.platforms[p]?['dartPluginClass'] as String?,
    ),
  );
  final androidPackage = plugin.platforms['android']?['package'] as String?;

  final nativeLibs = <String, String>{};
  if (!isFfi) {
    final List<String> linuxSrcs = _filesWithExtensions(
      layout.projectDir,
      'linux',
      const <String>{'.cc', '.cpp', '.c'},
      excludeDirectories: const <String>{'test'},
    );
    if (linuxSrcs.isNotEmpty) {
      final target = '${pkg}_linux_plugin';
      nativeLibs['linux'] = target;
      if (!_hasNamedRule(existing, 'flutter_linux_plugin_library', target)) {
        targets.addLoad(
          '@rules_flutter//flutter:linux.bzl',
          'flutter_linux_plugin_library',
        );
        final List<String> hdrs = _filesWithExtensions(
          layout.projectDir,
          'linux',
          const <String>{'.h', '.hh', '.hpp'},
          excludeDirectories: const <String>{'test'},
        );
        final buffer = StringBuffer();
        buffer.writeln('flutter_linux_plugin_library(');
        buffer.writeln('    name = "$target",');
        buffer.writeln('    srcs = [');
        buffer.write(_starlarkList(linuxSrcs, indent: '        '));
        buffer.writeln('    ],');
        if (hdrs.isNotEmpty) {
          buffer.writeln('    hdrs = [');
          buffer.write(_starlarkList(hdrs, indent: '        '));
          buffer.writeln('    ],');
        }
        if (Directory(
          p.join(layout.projectDir, 'linux', 'include'),
        ).existsSync()) {
          buffer.writeln('    includes = ["linux/include"],');
        }
        buffer.writeln(')');
        targets.blocks.add(buffer.toString());
      }
    }

    final List<String> windowsSrcs = _filesWithExtensions(
      layout.projectDir,
      'windows',
      const <String>{'.cc', '.cpp', '.c'},
      excludeDirectories: const <String>{'test'},
    );
    if (windowsSrcs.isNotEmpty) {
      final target = '${pkg}_windows_plugin';
      nativeLibs['windows'] = target;
      if (!_hasNamedRule(existing, 'flutter_windows_plugin_library', target)) {
        targets.addLoad(
          '@rules_flutter//flutter:windows.bzl',
          'flutter_windows_plugin_library',
        );
        final List<String> hdrs = _filesWithExtensions(
          layout.projectDir,
          'windows',
          const <String>{'.h', '.hh', '.hpp'},
          excludeDirectories: const <String>{'test'},
        );
        final buffer = StringBuffer();
        buffer.writeln('flutter_windows_plugin_library(');
        buffer.writeln('    name = "$target",');
        buffer.writeln('    srcs = [');
        buffer.write(_starlarkList(windowsSrcs, indent: '        '));
        buffer.writeln('    ],');
        if (hdrs.isNotEmpty) {
          buffer.writeln('    hdrs = [');
          buffer.write(_starlarkList(hdrs, indent: '        '));
          buffer.writeln('    ],');
        }
        if (Directory(
          p.join(layout.projectDir, 'windows', 'include'),
        ).existsSync()) {
          buffer.writeln('    includes = ["windows/include"],');
        }
        buffer.writeln(')');
        targets.blocks.add(buffer.toString());
      }
    }

    final List<String> iosSources = _filesWithExtensions(
      layout.projectDir,
      'ios',
      const <String>{'.swift', '.m', '.mm', '.c', '.cc', '.cpp'},
      excludeDirectories: const <String>{'RunnerTests'},
    );
    final List<String> iosFiles = _filesWithExtensions(
      layout.projectDir,
      'ios',
      const <String>{'.swift', '.m', '.mm', '.h', '.c', '.cc', '.cpp'},
      excludeDirectories: const <String>{'RunnerTests'},
    );
    final List<String> macosSources = _filesWithExtensions(
      layout.projectDir,
      'macos',
      const <String>{'.swift', '.m', '.mm', '.c', '.cc', '.cpp'},
      excludeDirectories: const <String>{'RunnerTests'},
    );
    final List<String> macosFiles = _filesWithExtensions(
      layout.projectDir,
      'macos',
      const <String>{'.swift', '.m', '.mm', '.h', '.c', '.cc', '.cpp'},
      excludeDirectories: const <String>{'RunnerTests'},
    );
    if (iosSources.isNotEmpty) {
      final target = '${pkg}_apple_ios';
      nativeLibs['ios'] = target;
      if (!_hasNamedRule(existing, 'flutter_apple_plugin_library', target)) {
        if (!_isSymbolLoaded(
              existing,
              '@rules_flutter//flutter:ios.bzl',
              'flutter_apple_plugin_library',
            ) &&
            !_isSymbolLoaded(
              existing,
              '@rules_flutter//flutter:macos.bzl',
              'flutter_apple_plugin_library',
            )) {
          targets.addLoad(
            '@rules_flutter//flutter:ios.bzl',
            'flutter_apple_plugin_library',
          );
        }
        final buffer = StringBuffer();
        buffer.writeln('flutter_apple_plugin_library(');
        buffer.writeln('    name = "$target",');
        buffer.writeln('    srcs = [');
        buffer.write(_starlarkList(iosFiles, indent: '        '));
        buffer.writeln('    ],');
        buffer.writeln('    module_name = "$pkg",');
        buffer.writeln('    platform = "ios",');
        buffer.writeln(')');
        targets.blocks.add(buffer.toString());
      }
    }
    if (macosSources.isNotEmpty) {
      final target = '${pkg}_apple_macos';
      nativeLibs['macos'] = target;
      if (!_hasNamedRule(existing, 'flutter_apple_plugin_library', target)) {
        if (!targets.loads.containsKey('@rules_flutter//flutter:ios.bzl') &&
            !targets.loads.containsKey('@rules_flutter//flutter:macos.bzl') &&
            !_isSymbolLoaded(
              existing,
              '@rules_flutter//flutter:ios.bzl',
              'flutter_apple_plugin_library',
            ) &&
            !_isSymbolLoaded(
              existing,
              '@rules_flutter//flutter:macos.bzl',
              'flutter_apple_plugin_library',
            )) {
          targets.addLoad(
            '@rules_flutter//flutter:macos.bzl',
            'flutter_apple_plugin_library',
          );
        }
        final buffer = StringBuffer();
        buffer.writeln('flutter_apple_plugin_library(');
        buffer.writeln('    name = "$target",');
        buffer.writeln('    srcs = [');
        buffer.write(_starlarkList(macosFiles, indent: '        '));
        buffer.writeln('    ],');
        buffer.writeln('    module_name = "$pkg",');
        buffer.writeln('    platform = "macos",');
        buffer.writeln(')');
        targets.blocks.add(buffer.toString());
      }
    }
  }

  if (!_hasNamedRule(existing, 'flutter_plugin', pluginTarget)) {
    targets.addLoad('@rules_flutter//flutter:defs.bzl', 'flutter_plugin');
    final buffer = StringBuffer();
    buffer.writeln('flutter_plugin(');
    buffer.writeln('    name = "$pluginTarget",');
    buffer.writeln(
      '    package_name = "${shared.escapeStarlarkString(layout.packageName)}",',
    );
    buffer.writeln('    srcs = glob(["lib/**/*.dart"]),');
    if (pluginDeps.isNotEmpty) {
      buffer.writeln('    deps = [');
      buffer.write(_starlarkList(pluginDeps, indent: '        '));
      buffer.writeln('    ],');
    }
    if (platforms.isNotEmpty) {
      buffer.writeln('    platforms = [');
      buffer.write(_starlarkList(platforms, indent: '        '));
      buffer.writeln('    ],');
    }
    if (pluginClass != null) {
      buffer.writeln(
        '    plugin_class = "${shared.escapeStarlarkString(pluginClass)}",',
      );
    }
    if (androidPackage != null && androidPackage.isNotEmpty) {
      buffer.writeln(
        '    android_package = "${shared.escapeStarlarkString(androidPackage)}",',
      );
    }
    if (dartPluginClass != null) {
      buffer.writeln(
        '    dart_plugin_class = "${shared.escapeStarlarkString(dartPluginClass)}",',
      );
    }
    final String json = jsonEncode(plugin.toPluginPlatformsJson());
    buffer.writeln(
      '    plugin_platforms_json = "${shared.escapeStarlarkString(json)}",',
    );
    if (nativeLibs['linux'] != null) {
      buffer.writeln('    linux_libs = [":${nativeLibs['linux']}"],');
    }
    if (nativeLibs['windows'] != null) {
      buffer.writeln('    windows_libs = [":${nativeLibs['windows']}"],');
    }
    if (nativeLibs['ios'] != null || nativeLibs['macos'] != null) {
      buffer.writeln('    apple_libs = select({');
      if (nativeLibs['ios'] != null) {
        buffer.writeln(
          '        "@platforms//os:ios": [":${nativeLibs['ios']}"],',
        );
      }
      if (nativeLibs['macos'] != null) {
        buffer.writeln(
          '        "@platforms//os:macos": [":${nativeLibs['macos']}"],',
        );
      }
      buffer.writeln('        "//conditions:default": [],');
      buffer.writeln('    }),');
    }
    if (isFfi) {
      buffer.writeln(
        '    # TODO: build the native library under `src/` and add it to `native_deps`.',
      );
      targets.warnings.add(
        'FFI plugin: build the native library under `src/` and add it to `native_deps`.',
      );
    }
    buffer.writeln(')');
    targets.blocks.add(buffer.toString());
  } else if (isFfi) {
    targets.warnings.add(
      'FFI plugin: build the native library under `src/` and add it to `native_deps`.',
    );
  }

  _addDartTests(
    targets,
    layout,
    pkg: pkg,
    hubName: hubName,
    existing: existing,
  );
  return targets;
}

void _addDartTests(
  _KindTargets targets,
  ProjectLayout layout, {
  required String pkg,
  required String hubName,
  required String existing,
}) {
  final List<String> testFiles = _dartTestFiles(layout.projectDir);
  if (testFiles.isEmpty) return;
  final List<String> testDeps = <String>{
    ':$pkg',
    ..._dependencyLabels(layout, hubName, includeDev: true),
  }.toList()..sort();
  for (final rel in testFiles) {
    final String targetName = rel.substring('test/'.length, rel.length - 5);
    if (_hasNamedRule(existing, 'flutter_test', targetName)) continue;
    targets.addLoad('@rules_flutter//flutter:defs.bzl', 'flutter_test');
    final buffer = StringBuffer();
    buffer.writeln('flutter_test(');
    buffer.writeln('    name = "$targetName",');
    buffer.writeln('    package_name = "$pkg",');
    buffer.writeln('    main = "$rel",');
    buffer.writeln('    deps = [');
    buffer.write(_starlarkList(testDeps, indent: '        '));
    buffer.writeln('    ],');
    buffer.writeln(')');
    targets.blocks.add(buffer.toString());
  }
}

String _renderNewModuleBazel(ProjectLayout layout) {
  final String moduleName = shared.sanitizeIdentifier(layout.packageName);
  final useRepos = <String>[
    'deps',
    ...layout.requiredPlatformRepos,
    'flutter_toolchains',
  ]..sort();
  final String repoArgs = useRepos.map((String r) => '"$r"').join(', ');
  final PlatformConfigs cfg = layout.platformConfigs;
  final pkgPrefix = layout.isSubfolder ? '//${layout.packagePrefix}:' : '//:';
  final buffer = StringBuffer();
  buffer.writeln('module(name = "$moduleName")');
  buffer.writeln();
  buffer.writeln(
    '# Replace <version>, <dart-version>, and integrity hashes from the',
  );
  buffer.writeln('# rules_flutter release notes until published on BCR.');
  buffer.writeln(
    'bazel_dep(name = "ai_rules_flutter", version = "<version>", repo_name = "rules_flutter")',
  );
  buffer.writeln(
    'bazel_dep(name = "ai_rules_dart", version = "$defaultRulesDartVersion", repo_name = "rules_dart")',
  );
  buffer.writeln(
    'bazel_dep(name = "gazelle", version = "$defaultGazelleVersion")',
  );
  if (cfg.android != null) {
    buffer.writeln(
      'bazel_dep(name = "rules_kotlin", version = "$defaultRulesKotlinVersion")',
    );
  }
  buffer.writeln();
  buffer.writeln(
    'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")',
  );
  buffer.writeln(
    'flutter.toolchain(flutter_version = "$defaultFlutterVersion")',
  );
  final bool hasIosSpm =
      cfg.ios != null && !cfg.ios!.hasPodfile && cfg.ios!.hasModelJson;
  final bool hasMacosSpm =
      cfg.macos != null && !cfg.macos!.hasPodfile && cfg.macos!.hasModelJson;
  if (hasIosSpm) {
    buffer.writeln(
      'flutter.swiftpm_model(model = "${pkgPrefix}swiftpm_model.json")',
    );
  }
  if (hasMacosSpm) {
    buffer.writeln(
      'flutter.swiftpm_model(model = "${pkgPrefix}swiftpm_model_macos.json")',
    );
  }
  buffer.writeln('flutter.pub(');
  buffer.writeln('    name = "deps",');
  buffer.writeln('    lock = "${layout.lockLabel}",');
  if (hasIosSpm) {
    buffer.writeln('    swiftpm_model = "${pkgPrefix}swiftpm_model.json",');
  }
  if (hasMacosSpm) {
    buffer.writeln(
      '    swiftpm_model_macos = "${pkgPrefix}swiftpm_model_macos.json",',
    );
  }
  buffer.writeln(')');
  buffer.writeln('use_repo(flutter, $repoArgs)');
  buffer.writeln();
  if (layout.isPubWorkspaceRoot) {
    buffer.writeln(
      'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")',
    );
    buffer.writeln('pub.project(lock = "${layout.lockLabel}")');
    buffer.writeln();
  }
  buffer.writeln('register_toolchains("@flutter_toolchains//:all")');
  if (cfg.android != null) {
    buffer.writeln();
    buffer.writeln(
      'android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")',
    );
    buffer.writeln(
      'android_model.pin(model = "${pkgPrefix}android_model.json")',
    );
    buffer.writeln('use_repo(android_model, "android_model")');
    buffer.writeln('register_toolchains("@android_model//:kotlin_toolchain")');
  }
  if (cfg.ios != null && cfg.ios!.hasPodfile) {
    buffer.writeln();
    buffer.writeln(
      'apple_model = use_extension("@rules_flutter//flutter:extensions.bzl", "apple_model")',
    );
    buffer.writeln('apple_model.pin(model = "${pkgPrefix}apple_model.json")');
    buffer.writeln('use_repo(apple_model, "apple_model")');
  }
  return buffer.toString();
}

class _ModuleInspection {
  const _ModuleInspection({
    required this.hubName,
    required this.hasRulesFlutterDep,
    required this.usesDefaultRepoName,
    required this.hasFlutterExtension,
    required this.hasFlutterToolchains,
    required this.readyForGazelle,
    required this.missingSummary,
    required this.missingSnippet,
  });

  final String hubName;
  final bool hasRulesFlutterDep;

  /// Whether the module is called `rules_flutter` in this workspace.
  final bool usesDefaultRepoName;
  final bool hasFlutterExtension;
  final bool hasFlutterToolchains;
  final bool readyForGazelle;
  final String missingSummary;
  final String missingSnippet;
}

_ModuleInspection _inspectModuleBazel(ProjectLayout layout) {
  final String? raw = layout.moduleBazelContent;
  if (raw == null) {
    return const _ModuleInspection(
      hubName: 'deps',
      hasRulesFlutterDep: false,
      usesDefaultRepoName: true,
      hasFlutterExtension: false,
      hasFlutterToolchains: false,
      readyForGazelle: false,
      missingSummary: '',
      missingSnippet: '',
    );
  }

  final String stripped = shared.stripStarlarkComments(raw);
  final bool hasRulesFlutterDep = RegExp(
    r'bazel_dep\s*\([^)]*name\s*=\s*["\x27]ai_rules_flutter["\x27]',
    dotAll: true,
  ).hasMatch(stripped);
  final bool hasGazelleDep = RegExp(
    r'bazel_dep\s*\([^)]*name\s*=\s*["\x27]gazelle["\x27]',
    dotAll: true,
  ).hasMatch(stripped);

  final Match? flutterExtMatch = RegExp(
    r'(\w+)\s*=\s*use_extension\s*\(\s*["\x27]@rules_flutter//flutter:extensions\.bzl["\x27]\s*,\s*["\x27]flutter["\x27]\s*\)',
  ).firstMatch(stripped);
  final hasFlutterExt = flutterExtMatch != null;
  final String flutterVar = flutterExtMatch?.group(1) ?? 'flutter';

  final bool hasToolchain = RegExp(
    '${RegExp.escape(flutterVar)}\\.toolchain\\s*\\(',
  ).hasMatch(stripped);

  final List<_FlutterPubDecl> pubDecls = _extractFlutterPubDecls(
    stripped,
    flutterVar,
  );
  final String? matchingHub = _findHubForLock(
    pubDecls,
    layout.lockLabel,
    isRoot: !layout.isSubfolder,
  );
  final hasPubForLock = matchingHub != null;
  final String hubName = matchingHub ?? _pickHubName(layout, pubDecls);

  final Set<String> usedRepos = shared.extractUseRepos(stripped, flutterVar);
  final requiredRepos = <String>[
    hubName,
    ...layout.requiredPlatformRepos,
    'flutter_toolchains',
  ]..sort();
  final missingRepos = <String>[
    for (final String r in requiredRepos)
      if (!usedRepos.contains(r)) r,
  ];

  final bool hasRegisterToolchains = RegExp(
    r'register_toolchains\s*\([^)]*flutter_toolchains',
    dotAll: true,
  ).hasMatch(stripped);

  final Match? pubExtMatch = RegExp(
    r'(\w+)\s*=\s*use_extension\s*\(\s*["\x27]@rules_dart//dart/pub:extensions\.bzl["\x27]\s*,\s*["\x27]pub["\x27]\s*\)',
  ).firstMatch(stripped);
  final hasPubExt = pubExtMatch != null;
  final String pubVar = pubExtMatch?.group(1) ?? 'pub';
  final bool hasPubProject =
      !layout.isPubWorkspaceRoot ||
      RegExp(
        '${RegExp.escape(pubVar)}\\.project\\s*\\([^)]*lock\\s*=\\s*["\x27]${RegExp.escape(layout.lockLabel)}["\x27]',
        dotAll: true,
      ).hasMatch(stripped);

  final lines = <String>[];
  final missingLabels = <String>[];

  if (!hasGazelleDep) {
    lines.add(
      'bazel_dep(name = "gazelle", version = "$defaultGazelleVersion")',
    );
    missingLabels.add('gazelle');
  }
  if (!hasFlutterExt) {
    lines.add(
      'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")',
    );
    missingLabels.add('flutter extension');
  }
  if (!hasToolchain) {
    lines.add(
      '$flutterVar.toolchain(flutter_version = "$defaultFlutterVersion")',
    );
    missingLabels.add('$flutterVar.toolchain');
  }
  if (!hasPubForLock) {
    lines.add('$flutterVar.pub(');
    lines.add('    name = "$hubName",');
    lines.add('    lock = "${layout.lockLabel}",');
    lines.add(')');
    missingLabels.add('$flutterVar.pub');
  }
  if (missingRepos.isNotEmpty) {
    final String joined = missingRepos.map((String r) => '"$r"').join(', ');
    lines.add('use_repo($flutterVar, $joined)');
    missingLabels.add('use_repo (${missingRepos.join(', ')})');
  }
  if (layout.isPubWorkspaceRoot && (!hasPubExt || !hasPubProject)) {
    if (!hasPubExt) {
      lines.add(
        'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")',
      );
    }
    if (!hasPubProject) {
      lines.add('$pubVar.project(lock = "${layout.lockLabel}")');
    }
    missingLabels.add('pub.project');
  }
  if (!hasRegisterToolchains) {
    lines.add('register_toolchains("@flutter_toolchains//:all")');
    missingLabels.add('register_toolchains');
  }
  final PlatformConfigs cfg = layout.platformConfigs;
  final pkgPrefix = layout.isSubfolder ? '//${layout.packagePrefix}:' : '//:';
  if (cfg.android != null) {
    final bool hasKotlin = RegExp(
      r'bazel_dep\s*\([^)]*name\s*=\s*["\x27]rules_kotlin["\x27]',
      dotAll: true,
    ).hasMatch(stripped);
    final bool hasAndroidModel = RegExp(
      r'\bandroid_model\.pin\s*\(',
    ).hasMatch(stripped);
    if (!hasKotlin) {
      lines.add(
        'bazel_dep(name = "rules_kotlin", version = "$defaultRulesKotlinVersion")',
      );
      missingLabels.add('rules_kotlin');
    }
    if (!hasAndroidModel) {
      lines.add(
        'android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")\n'
        'android_model.pin(model = "${pkgPrefix}android_model.json")\n'
        'use_repo(android_model, "android_model")\n'
        'register_toolchains("@android_model//:kotlin_toolchain")',
      );
      missingLabels.add('android_model');
    }
  }
  if (cfg.ios != null &&
      cfg.ios!.hasPodfile &&
      !RegExp(r'\bapple_model\.pin\s*\(').hasMatch(stripped)) {
    lines.add(
      'apple_model = use_extension("@rules_flutter//flutter:extensions.bzl", "apple_model")\n'
      'apple_model.pin(model = "${pkgPrefix}apple_model.json")\n'
      'use_repo(apple_model, "apple_model")',
    );
    missingLabels.add('apple_model');
  }

  final bool readyForGazelle =
      hasRulesFlutterDep &&
      hasGazelleDep &&
      hasFlutterExt &&
      hasPubForLock &&
      usedRepos.contains(hubName) &&
      usedRepos.contains('flutter_toolchains') &&
      hasRegisterToolchains;

  return _ModuleInspection(
    hubName: hubName,
    hasRulesFlutterDep: hasRulesFlutterDep,
    usesDefaultRepoName: _usesDefaultRepoName(stripped),
    hasFlutterExtension: hasFlutterExt,
    hasFlutterToolchains:
        usedRepos.contains('flutter_toolchains') && hasRegisterToolchains,
    readyForGazelle: readyForGazelle,
    missingSummary: missingLabels.isEmpty
        ? ''
        : 'Add missing declarations (${missingLabels.join(', ')}).',
    missingSnippet: lines.join('\n'),
  );
}

bool _usesDefaultRepoName(String stripped) {
  for (final Match match in RegExp(
    r'\bbazel_dep\s*\(',
  ).allMatches(stripped)) {
    final String? body = shared.balancedParenBody(stripped, match.end - 1);
    if (body == null) continue;
    if (RegExp(
          r'\bname\s*=\s*["\x27]ai_rules_flutter["\x27]',
        ).hasMatch(body) &&
        RegExp(
          r'\brepo_name\s*=\s*["\x27]rules_flutter["\x27]',
        ).hasMatch(body)) {
      return true;
    }
  }
  return false;
}

class _FlutterPubDecl {
  const _FlutterPubDecl({required this.name, required this.lock});

  final String name;
  final String lock;
}

List<_FlutterPubDecl> _extractFlutterPubDecls(
  String stripped,
  String flutterVar,
) {
  final result = <_FlutterPubDecl>[];
  final pattern = RegExp('${RegExp.escape(flutterVar)}\\.pub\\s*\\(');
  for (final Match match in pattern.allMatches(stripped)) {
    final String? body = shared.balancedParenBody(stripped, match.end - 1);
    if (body == null) continue;
    final Match? nameMatch = RegExp(
      r'name\s*=\s*["\x27]([^"\x27]+)["\x27]',
    ).firstMatch(body);
    final Match? lockMatch = RegExp(
      r'lock\s*=\s*["\x27]([^"\x27]+)["\x27]',
    ).firstMatch(body);
    if (nameMatch != null && lockMatch != null) {
      result.add(
        _FlutterPubDecl(name: nameMatch.group(1)!, lock: lockMatch.group(1)!),
      );
    }
  }
  return result;
}

String? _findHubForLock(
  List<_FlutterPubDecl> decls,
  String lockLabel, {
  required bool isRoot,
}) {
  for (final decl in decls) {
    if (decl.lock == lockLabel) return decl.name;
    if (isRoot && decl.lock == 'pubspec.lock') return decl.name;
  }
  return null;
}

String _pickHubName(ProjectLayout layout, List<_FlutterPubDecl> decls) {
  final usedNames = <String>{for (final _FlutterPubDecl d in decls) d.name};
  if (!usedNames.contains('deps')) return 'deps';
  final base = '${shared.sanitizeIdentifier(layout.packageName)}_deps';
  if (!usedNames.contains(base)) return base;
  var index = 2;
  while (usedNames.contains('${base}_$index')) {
    index++;
  }
  return '${base}_$index';
}
