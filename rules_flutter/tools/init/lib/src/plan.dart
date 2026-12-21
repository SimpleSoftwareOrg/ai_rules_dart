/// File planning, existing-file inspection, and diff rendering for `init`.
library;

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/src/inspect.dart';
import 'package:rules_flutter_init/src/platforms.dart';
import 'package:rules_flutter_init/src/targets.dart';
import 'package:yaml/yaml.dart';

/// Default Bazel version written to `.bazelversion`.
const String defaultBazelVersion = '9.3.0';

/// Default Flutter SDK version suggested in `MODULE.bazel`.
const String defaultFlutterVersion = '3.47.9';

/// Default `ai_rules_dart` floor version suggested for new `MODULE.bazel` files.
const String defaultRulesDartVersion = '1.2.0';

/// Default `gazelle` version matching `rules_dart/MODULE.bazel`.
const String defaultGazelleVersion = '0.54.0';

/// Default `rules_kotlin` version for `android_model`.
const String defaultRulesKotlinVersion = '2.4.20';

/// A new file to be created by `init`.
class PlannedFileCreate {
  /// Creates a [PlannedFileCreate].
  const PlannedFileCreate({
    required this.absolutePath,
    required this.displayPath,
    required this.content,
  });

  /// Destination file path on disk.
  final String absolutePath;

  /// Path relative to [ProjectLayout.workspaceRoot] for output and diffs.
  final String displayPath;

  /// Full file text to write.
  final String content;
}

/// An existing file that `init` never overwrites, along with the missing snippet.
class ExistingFileAddition {
  /// Creates an [ExistingFileAddition].
  const ExistingFileAddition({
    required this.displayPath,
    required this.reason,
    required this.snippet,
  });

  /// Path relative to [ProjectLayout.workspaceRoot].
  final String displayPath;

  /// Short explanation of why the snippet is needed.
  final String reason;

  /// Text snippet the user should add to the existing file.
  final String snippet;
}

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
    required this.pinCommands,
    required this.buildCommands,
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

  /// Pin target labels (`//:android_pin`, `//:swiftpm_pin`, ...) to run next.
  final List<String> pinCommands;

  /// Platform build arguments (`//:<app>_linux`, `-c dbg ... //:<app>_ios`, ...).
  final List<String> buildCommands;
}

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

  _planBazelVersion(layout, creates: creates, additions: additions);
  _planBazelRc(layout, creates: creates, additions: additions);
  _planGitignore(layout, creates: creates, additions: additions);
  _planAnalysisOptions(layout, creates: creates, additions: additions);
  final PlatformTargetsPlan platformTargets = planPlatformTargets(
    layout,
    existingBuildStripped: layout.projectBuildContent == null
        ? null
        : _stripStarlarkComments(layout.projectBuildContent!),
  );

  final bool rootBuildHasGazelle = _planBuildFiles(
    layout,
    hubName: moduleInfo.hubName,
    platformTargets: platformTargets,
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

  final bool needsManualGazelleRun =
      !gazellePreconditionsMet &&
      (creates.any((PlannedFileCreate f) => f.displayPath == 'BUILD.bazel') ||
          additions.any(
            (ExistingFileAddition a) => a.displayPath == 'BUILD.bazel',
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
    warnings: platformTargets.warnings,
    pinCommands: platformTargets.pinCommands,
    buildCommands: platformTargets.buildCommands,
  );
}

/// Renders a unified-diff style preview for a [PlannedFileCreate].
String formatCreateDiff(PlannedFileCreate create) {
  final List<String> lines = create.content.split('\n');
  // Drop trailing empty element from final newline when counting lines.
  final int count = lines.isNotEmpty && lines.last.isEmpty
      ? lines.length - 1
      : lines.length;
  final String body = lines
      .take(count)
      .map((String line) => '+$line')
      .join('\n');
  return '--- /dev/null\n'
      '+++ b/${create.displayPath}\n'
      '@@ -0,0 +1,$count @@\n'
      '$body';
}

void _planBazelVersion(
  ProjectLayout layout, {
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final String? existing = layout.bazelVersionContent;
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, '.bazelversion'),
        displayPath: '.bazelversion',
        content: '$defaultBazelVersion\n',
      ),
    );
    return;
  }

  final String trimmed = existing.trim();
  if (trimmed.isEmpty || !_isBazel9OrNewer(trimmed)) {
    additions.add(
      const ExistingFileAddition(
        displayPath: '.bazelversion',
        reason: 'rules_flutter requires Bazel $defaultBazelVersion or newer.',
        snippet: defaultBazelVersion,
      ),
    );
  }
}

bool _isBazel9OrNewer(String raw) {
  final String firstLine = raw.split('\n').first.trim();
  final Match? match = RegExp(r'^(\d+)\.').firstMatch(firstLine);
  if (match == null) return false;
  final int? major = int.tryParse(match.group(1)!);
  return major != null && major >= 9;
}

void _planBazelRc(
  ProjectLayout layout, {
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final String? existing = layout.bazelRcContent;
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, '.bazelrc'),
        displayPath: '.bazelrc',
        content:
            '# Windows only: lets Bazel create real symlinks instead of copies.\n'
            'startup --windows_enable_symlinks\n'
            '\n'
            '# Optional local overrides (ignored if missing).\n'
            'try-import %workspace%/.bazelrc.user\n',
      ),
    );
    return;
  }

  final List<String> activeLines = _nonCommentLines(existing);
  final bool hasSymlinks = activeLines.any(
    (String line) => line.contains('--windows_enable_symlinks'),
  );
  if (!hasSymlinks) {
    additions.add(
      const ExistingFileAddition(
        displayPath: '.bazelrc',
        reason: 'Windows builds need real symlinks enabled in .bazelrc.',
        snippet: 'startup --windows_enable_symlinks',
      ),
    );
  }
}

void _planGitignore(
  ProjectLayout layout, {
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final String? existing = layout.gitignoreContent;
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, '.gitignore'),
        displayPath: '.gitignore',
        content: '/bazel-*\n',
      ),
    );
    return;
  }

  final bool hasBazelIgnore = _nonCommentLines(existing).any((String line) {
    final String pattern = line.trim();
    return pattern == '/bazel-*' ||
        pattern == '/bazel-*/' ||
        pattern == 'bazel-*' ||
        pattern == 'bazel-*/';
  });
  if (!hasBazelIgnore) {
    additions.add(
      const ExistingFileAddition(
        displayPath: '.gitignore',
        reason:
            'Ignore Bazel convenience symlinks created at the workspace root.',
        snippet: '/bazel-*',
      ),
    );
  }
}

void _planAnalysisOptions(
  ProjectLayout layout, {
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final displayPath = layout.isSubfolder
      ? '${layout.packagePrefix}/analysis_options.yaml'
      : 'analysis_options.yaml';
  final String? existing = layout.analysisOptionsContent;
  if (existing == null) {
    final buffer = StringBuffer();
    if (layout.hasFlutterLints) {
      buffer.writeln('include: package:flutter_lints/flutter.yaml');
      buffer.writeln();
    }
    buffer.writeln('analyzer:');
    buffer.writeln('  exclude:');
    buffer.writeln('    - "bazel-*/**"');
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.projectDir, 'analysis_options.yaml'),
        displayPath: displayPath,
        content: buffer.toString(),
      ),
    );
    return;
  }

  final _AnalysisExcludeStatus status = _checkAnalysisExclude(existing);
  if (status.hasBazelExclude) return;
  final String snippet;
  final String reason;
  if (status.hasAnalyzerExcludeSection) {
    snippet = '    - "bazel-*/**"';
    reason =
        'Add `bazel-*/**` under the existing `analyzer: exclude:` list to '
        'exclude Bazel output symlinks.';
  } else if (status.hasAnalyzerSection) {
    snippet = '  exclude:\n    - "bazel-*/**"';
    reason =
        'Add an `exclude:` list under the existing `analyzer:` section to '
        'exclude Bazel output symlinks.';
  } else {
    snippet = 'analyzer:\n  exclude:\n    - "bazel-*/**"';
    reason =
        'Exclude Bazel output symlinks from the Dart analyzer under '
        '`analyzer: exclude:`.';
  }
  additions.add(
    ExistingFileAddition(
      displayPath: displayPath,
      reason: reason,
      snippet: snippet,
    ),
  );
}

class _AnalysisExcludeStatus {
  const _AnalysisExcludeStatus({
    required this.hasAnalyzerSection,
    required this.hasAnalyzerExcludeSection,
    required this.hasBazelExclude,
  });

  final bool hasAnalyzerSection;
  final bool hasAnalyzerExcludeSection;
  final bool hasBazelExclude;
}

_AnalysisExcludeStatus _checkAnalysisExclude(String content) {
  const none = _AnalysisExcludeStatus(
    hasAnalyzerSection: false,
    hasAnalyzerExcludeSection: false,
    hasBazelExclude: false,
  );
  final Object? doc;
  try {
    doc = loadYaml(content);
  } on YamlException {
    return none;
  }
  if (doc is! YamlMap) return none;
  final Object? analyzer = doc['analyzer'];
  if (analyzer is! YamlMap) return none;
  final Object? exclude = analyzer['exclude'];
  if (exclude is! YamlList) {
    return const _AnalysisExcludeStatus(
      hasAnalyzerSection: true,
      hasAnalyzerExcludeSection: false,
      hasBazelExclude: false,
    );
  }
  final bool hasBazel = exclude.any((Object? item) {
    if (item is! String) return false;
    final String s = item.trim();
    return s == 'bazel-*/**' ||
        s == 'bazel-*' ||
        s == 'bazel-*/' ||
        s == 'bazel-*/**/*';
  });
  return _AnalysisExcludeStatus(
    hasAnalyzerSection: true,
    hasAnalyzerExcludeSection: true,
    hasBazelExclude: hasBazel,
  );
}

bool _planBuildFiles(
  ProjectLayout layout, {
  required String hubName,
  required PlatformTargetsPlan platformTargets,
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
        ),
      ),
    );
    rootBuildHasGazelle = true;
  } else {
    final String stripped = _stripStarlarkComments(rootBuild);
    final bool hasDirective = _hasFlutterRulesDirective(rootBuild);
    final bool hasGazelleRule = RegExp(r'\bgazelle\s*\(').hasMatch(stripped);
    final bool needsExports =
        !layout.isSubfolder && !_exportsLockFile(stripped);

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
      final loads = <String, List<String>>{
        for (final MapEntry<String, List<String>> e
            in platformTargets.loads.entries)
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
      for (final String block in platformTargets.blocks) {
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
      final String strippedSub = _stripStarlarkComments(subBuild);
      final parts = <String>[];
      if (!_hasFlutterRulesDirective(subBuild)) {
        parts.add('# gazelle:dart_flutter_rules on');
      }
      if (nonDefaultHub && !subBuild.contains('gazelle:dart_pub_deps_repo')) {
        parts.add('# gazelle:dart_pub_deps_repo $hubName');
      }
      if (!_exportsLockFile(strippedSub)) {
        parts.add('exports_files(["pubspec.lock"])');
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

bool _exportsLockFile(String strippedBuild) {
  return RegExp(
    r'\bexports_files\s*\([^)]*["\x27]pubspec\.lock["\x27]',
    dotAll: true,
  ).hasMatch(strippedBuild);
}

String _renderRootBuildBazel({
  required String hubName,
  required bool exportRootLock,
  PlatformTargetsPlan? platformTargets,
}) {
  final buffer = StringBuffer();
  final loads = <String, List<String>>{
    '@gazelle//:def.bzl': <String>['gazelle', 'gazelle_binary'],
    if (platformTargets != null) ...platformTargets.loads,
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
  if (platformTargets != null) {
    for (final String block in platformTargets.blocks) {
      buffer.writeln();
      buffer.write(block);
      if (!block.endsWith('\n')) buffer.writeln();
    }
  }
  return buffer.toString();
}

String _renderNewModuleBazel(ProjectLayout layout) {
  final String moduleName = _sanitizeIdentifier(layout.packageName);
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
    required this.hasFlutterExtension,
    required this.hasFlutterToolchains,
    required this.readyForGazelle,
    required this.missingSummary,
    required this.missingSnippet,
  });

  final String hubName;
  final bool hasRulesFlutterDep;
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
      hasFlutterExtension: false,
      hasFlutterToolchains: false,
      readyForGazelle: false,
      missingSummary: '',
      missingSnippet: '',
    );
  }

  final String stripped = _stripStarlarkComments(raw);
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

  final Set<String> usedRepos = _extractUseRepos(stripped, flutterVar);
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
    final String? body = _balancedParenBody(stripped, match.end - 1);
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
  final base = '${_sanitizeIdentifier(layout.packageName)}_deps';
  if (!usedNames.contains(base)) return base;
  var index = 2;
  while (usedNames.contains('${base}_$index')) {
    index++;
  }
  return '${base}_$index';
}

Set<String> _extractUseRepos(String stripped, String flutterVar) {
  final repos = <String>{};
  final pattern = RegExp(
    '\\buse_repo\\s*\\(\\s*${RegExp.escape(flutterVar)}\\b',
  );
  for (final Match match in pattern.allMatches(stripped)) {
    final int openParen = stripped.indexOf('(', match.start);
    if (openParen < 0) continue;
    final String? body = _balancedParenBody(stripped, openParen);
    if (body == null) continue;
    for (final Match m in RegExp(
      r'["\x27]([^"\x27]+)["\x27]',
    ).allMatches(body)) {
      repos.add(m.group(1)!);
    }
  }
  return repos;
}

String? _balancedParenBody(String text, int openIndex) {
  var depth = 0;
  String? quote;
  var escaped = false;
  for (var i = openIndex; i < text.length; i++) {
    final int unit = text.codeUnitAt(i);
    if (quote != null) {
      if (escaped) {
        escaped = false;
      } else if (unit == 0x5C) {
        escaped = true;
      } else if (text.startsWith(quote, i)) {
        i += quote.length - 1;
        quote = null;
      }
      continue;
    }
    final String? delim = _quoteDelimiter(text, i);
    if (delim != null) {
      quote = delim;
      i += delim.length - 1;
    } else if (unit == 0x28) {
      depth++;
    } else if (unit == 0x29) {
      depth--;
      if (depth == 0) {
        return text.substring(openIndex + 1, i);
      }
    }
  }
  return null;
}

String _stripStarlarkComments(String content) {
  final buffer = StringBuffer();
  String? quote;
  var escaped = false;
  var inComment = false;

  for (var i = 0; i < content.length; i++) {
    final int unit = content.codeUnitAt(i);
    if (inComment) {
      if (unit == 0x0A) {
        inComment = false;
        buffer.writeCharCode(unit);
      }
      continue;
    }
    if (quote != null) {
      if (escaped) {
        buffer.writeCharCode(unit);
        escaped = false;
      } else if (unit == 0x5C) {
        buffer.writeCharCode(unit);
        escaped = true;
      } else if (content.startsWith(quote, i)) {
        buffer.write(quote);
        i += quote.length - 1;
        quote = null;
      } else {
        buffer.writeCharCode(unit);
      }
      continue;
    }
    if (unit == 0x23) {
      inComment = true;
      continue;
    }
    final String? delim = _quoteDelimiter(content, i);
    if (delim != null) {
      buffer.write(delim);
      quote = delim;
      i += delim.length - 1;
      continue;
    }
    buffer.writeCharCode(unit);
  }
  return buffer.toString();
}

String? _quoteDelimiter(String text, int index) {
  final int unit = text.codeUnitAt(index);
  if (unit != 0x22 && unit != 0x27) return null;
  final ch = String.fromCharCode(unit);
  if (index + 2 < text.length &&
      text.codeUnitAt(index + 1) == unit &&
      text.codeUnitAt(index + 2) == unit) {
    return '$ch$ch$ch';
  }
  return ch;
}

bool _hasFlutterRulesDirective(String buildContent) {
  final pattern = RegExp(
    r'^[ \t]*#[ \t]*gazelle:dart_flutter_rules(?:[ \t]+(\S+))?',
    multiLine: true,
  );
  final Iterable<RegExpMatch> matches = pattern.allMatches(buildContent);
  if (matches.isEmpty) return false;
  final String value = (matches.last.group(1) ?? '').toLowerCase();
  return value != 'false' && value != 'off';
}

List<String> _nonCommentLines(String content) {
  return <String>[
    for (final String line in content.split('\n'))
      if (line.trim().isNotEmpty && !line.trimLeft().startsWith('#'))
        line.trim(),
  ];
}

String _sanitizeIdentifier(String raw) {
  final String lower = raw.toLowerCase().replaceAll(RegExp('[^a-z0-9_]'), '_');
  if (lower.isEmpty || RegExp('^[0-9_]').hasMatch(lower)) {
    return 'flutter_app';
  }
  return lower;
}
