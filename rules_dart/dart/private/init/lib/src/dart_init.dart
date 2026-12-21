/// Project initializer for plain Dart projects (`@rules_dart//dart:init`).
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:rules_dart_init/src/defaults.dart';
import 'package:rules_dart_init/src/files.dart';
import 'package:rules_dart_init/src/options.dart';
import 'package:rules_dart_init/src/pubspec.dart';
import 'package:rules_dart_init/src/starlark.dart';
import 'package:rules_dart_init/src/workspace.dart';

/// Result returned by a [CommandRunner] invocation.
class CommandResult {
  /// Creates a [CommandResult].
  const CommandResult({required this.exitCode});

  /// Process exit code (`0` means success).
  final int exitCode;
}

/// Callback used to execute `bazel run` subprocesses (injectable for tests).
typedef CommandRunner = Future<CommandResult> Function(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
});

/// Canonical `@rules_dart` repository prefix for `bazel run`.
String rulesDartPrefixFor(String repoName) =>
    repoName.isEmpty ? '@rules_dart' : '@@$repoName';

/// Parsed command-line options for the Dart initializer.
class DartInitOptions {
  /// Creates parsed [DartInitOptions].
  const DartInitOptions({required this.common});

  /// Parses [args] with [environment] defaults.
  factory DartInitOptions.parse(
    List<String> args, {
    required Map<String, String> environment,
    required String fallbackCwd,
  }) {
    final ArgParser parser = _buildParser();
    final ArgResults results;
    try {
      results = parser.parse(args);
    } on FormatException catch (e) {
      throw InitUsageException(e.message, parser.usage);
    }
    if (results.rest.isNotEmpty) {
      throw InitUsageException(
        'Unexpected positional arguments: ${results.rest.join(' ')}',
        parser.usage,
      );
    }
    return DartInitOptions(
      common: parseCommonInitOptions(
        results,
        environment: environment,
        fallbackCwd: fallbackCwd,
      ),
    );
  }

  /// Shared options.
  final CommonInitOptions common;

  /// Project directory containing `pubspec.yaml`.
  String get cwd => common.cwd;

  /// Bazel executable name or path.
  String get bazel => common.bazel;

  /// Whether to preview changes without writing files.
  bool get dryRun => common.dryRun;

  /// Whether to run pub get when the lock is missing.
  bool get runPub => common.runPub;

  /// Whether to run Gazelle when configured.
  bool get runGazelle => common.runGazelle;

  /// Whether `--help` was requested.
  bool get help => common.help;

  /// Formatted CLI usage text.
  static String usageText() => _buildParser().usage;

  static ArgParser _buildParser() {
    final parser = ArgParser();
    addCommonInitOptions(
      parser,
      cwdHelp: 'Dart project directory (defaults to BUILD_WORKING_DIRECTORY or cwd).',
      pubHelp: 'Run `bazel run @rules_dart//dart -- pub get` when pubspec.lock is missing.',
      gazelleHelp: 'Run //:gazelle when MODULE.bazel declares Gazelle and pub.from_lock.',
    );
    return parser;
  }
}

/// Discovered layout of a Dart project and its enclosing Bazel workspace.
class DartProjectLayout {
  /// Creates a [DartProjectLayout].
  const DartProjectLayout({
    required this.projectDir,
    required this.workspaceRoot,
    required this.packagePrefix,
    required this.pubspec,
    required this.hasPubspecLock,
    required this.moduleBazelContent,
    required this.bazelVersionContent,
    required this.bazelRcContent,
    required this.gitignoreContent,
    required this.analysisOptionsContent,
    required this.rootBuildContent,
    required this.projectBuildContent,
    required this.lockPackageNames,
  });

  /// Canonical project directory containing `pubspec.yaml`.
  final String projectDir;

  /// Canonical Bazel workspace root (`MODULE.bazel` location).
  final String workspaceRoot;

  /// POSIX Bazel package path from [workspaceRoot] to [projectDir].
  final String packagePrefix;

  /// Parsed pubspec metadata.
  final PubspecInfo pubspec;

  /// Whether `pubspec.lock` exists in [projectDir].
  final bool hasPubspecLock;

  /// Contents of `workspaceRoot/MODULE.bazel`, or `null`.
  final String? moduleBazelContent;

  /// Contents of `workspaceRoot/.bazelversion`, or `null`.
  final String? bazelVersionContent;

  /// Contents of `workspaceRoot/.bazelrc`, or `null`.
  final String? bazelRcContent;

  /// Contents of `workspaceRoot/.gitignore`, or `null`.
  final String? gitignoreContent;

  /// Contents of `projectDir/analysis_options.yaml`, or `null`.
  final String? analysisOptionsContent;

  /// Contents of `workspaceRoot/BUILD.bazel`, or `null`.
  final String? rootBuildContent;

  /// Contents of `projectDir/BUILD.bazel`, or `null`.
  final String? projectBuildContent;

  /// Package names present in the project's `pubspec.lock`.
  final Set<String> lockPackageNames;

  /// Package `name:` declared in `pubspec.yaml`.
  String get packageName => pubspec.name;

  /// Whether the project is in a subfolder of an enclosing Bazel workspace.
  bool get isSubfolder => packagePrefix.isNotEmpty;

  /// Bazel label of `pubspec.lock` relative to [workspaceRoot].
  String get lockLabel =>
      isSubfolder ? '//$packagePrefix:pubspec.lock' : '//:pubspec.lock';
}

/// Inspects [cwd] and any enclosing Bazel workspace.
DartProjectLayout inspectDartProject(String cwd) {
  final String projectDir = p.canonicalize(cwd);
  final String pubspecPath = p.join(projectDir, 'pubspec.yaml');
  if (!File(pubspecPath).existsSync()) {
    throw InitProjectException(
      'No pubspec.yaml found in $projectDir. '
      'Run `bazel run @rules_dart//dart:init` inside a Dart project directory.',
    );
  }

  final PubspecInfo pubspec = parsePubspecFile(pubspecPath);
  final String workspaceRoot = findWorkspaceRoot(
    projectDir,
    moduleName: 'rules_dart',
  );
  final String rel = workspaceDisplayPath(projectDir, workspaceRoot);
  final packagePrefix = rel;

  final String? rootBuild = readBuildFile(workspaceRoot);
  final String? projectBuild = packagePrefix.isEmpty
      ? rootBuild
      : readBuildFile(projectDir);
  final String lockPath = p.join(projectDir, 'pubspec.lock');

  return DartProjectLayout(
    projectDir: projectDir,
    workspaceRoot: workspaceRoot,
    packagePrefix: packagePrefix,
    pubspec: pubspec,
    hasPubspecLock: File(lockPath).existsSync(),
    moduleBazelContent: readIfExists(p.join(workspaceRoot, 'MODULE.bazel')),
    bazelVersionContent: readIfExists(p.join(workspaceRoot, '.bazelversion')),
    bazelRcContent: readIfExists(p.join(workspaceRoot, '.bazelrc')),
    gitignoreContent: readIfExists(p.join(workspaceRoot, '.gitignore')),
    analysisOptionsContent: readIfExists(
      p.join(projectDir, 'analysis_options.yaml'),
    ),
    rootBuildContent: rootBuild,
    projectBuildContent: projectBuild,
    lockPackageNames: readLockPackageNames(lockPath),
  );
}

/// Complete non-mutating plan for a plain Dart project.
class DartInitPlan {
  /// Creates a [DartInitPlan].
  const DartInitPlan({
    required this.files,
    required this.hubName,
    required this.moduleCreatedFromTemplate,
    required this.canRunPubGet,
    required this.gazellePreconditionsMet,
    required this.gazelleTargetLabel,
    required this.needsManualGazelleRun,
    required this.warnings,
  });

  /// Files to write and snippets to print.
  final InitFilePlan files;

  /// Resolved `pub.from_lock` hub name.
  final String hubName;

  /// Whether `MODULE.bazel` did not exist and is created from template.
  final bool moduleCreatedFromTemplate;

  /// Whether `bazel run @rules_dart//dart -- pub get` can execute right away.
  final bool canRunPubGet;

  /// Whether existing `MODULE.bazel` and `BUILD.bazel` satisfy Gazelle.
  final bool gazellePreconditionsMet;

  /// Root `gazelle` target label.
  final String gazelleTargetLabel;

  /// Whether the user still needs to run Gazelle later.
  final bool needsManualGazelleRun;

  /// Actionable warnings discovered while inspecting the project.
  final List<String> warnings;
}

/// Computes the [DartInitPlan] for [layout] without writing any files.
DartInitPlan buildDartInitPlan(DartProjectLayout layout) {
  final creates = <PlannedFileCreate>[];
  final additions = <ExistingFileAddition>[];
  final warnings = <String>[];

  final _DartModuleInspection moduleInfo = _inspectDartModule(layout);
  final moduleCreated = layout.moduleBazelContent == null;

  if (moduleCreated) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, 'MODULE.bazel'),
        displayPath: 'MODULE.bazel',
        content: _renderDartModuleBazel(layout, hubName: moduleInfo.hubName),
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

  planBazelVersion(
    layout.workspaceRoot,
    existing: layout.bazelVersionContent,
    moduleName: 'rules_dart',
    creates: creates,
    additions: additions,
  );
  _planDartBazelRc(layout, creates: creates, additions: additions);
  planGitignore(
    layout.workspaceRoot,
    existing: layout.gitignoreContent,
    creates: creates,
    additions: additions,
  );
  planAnalysisOptions(
    projectDir: layout.projectDir,
    displayPath: layout.isSubfolder
        ? '${layout.packagePrefix}/analysis_options.yaml'
        : 'analysis_options.yaml',
    existing: layout.analysisOptionsContent,
    creates: creates,
    additions: additions,
  );

  final bool rootBuildHasGazelle = _planDartBuildFiles(
    layout,
    hubName: moduleInfo.hubName,
    creates: creates,
    additions: additions,
  );

  final bool canRunPubGet =
      !layout.hasPubspecLock &&
      !moduleCreated &&
      moduleInfo.hasRulesDartDep &&
      moduleInfo.hasDartExtension &&
      moduleInfo.hasDartToolchains;

  final bool gazellePreconditionsMet =
      !moduleCreated && moduleInfo.readyForGazelle && rootBuildHasGazelle;

  final bool needsManualGazelleRun =
      !gazellePreconditionsMet &&
      (creates.any(
            (PlannedFileCreate f) => f.displayPath.endsWith('BUILD.bazel'),
          ) ||
          additions.any(
            (ExistingFileAddition a) => a.displayPath.endsWith('BUILD.bazel'),
          ) ||
          rootBuildHasGazelle);

  return DartInitPlan(
    files: InitFilePlan(creates: creates, additions: additions),
    hubName: moduleInfo.hubName,
    moduleCreatedFromTemplate: moduleCreated,
    canRunPubGet: canRunPubGet,
    gazellePreconditionsMet: gazellePreconditionsMet,
    gazelleTargetLabel: '//:gazelle',
    needsManualGazelleRun: needsManualGazelleRun,
    warnings: warnings,
  );
}

void _planDartBazelRc(
  DartProjectLayout layout, {
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  const analysisLines = <String>[
    'test --aspects=@rules_dart//dart:analyze.bzl%dart_analyze',
    'test --output_groups=+dart_analyze',
    'test --output_groups=+dart_format',
    'common --@rules_dart//dart:analysis_config=//:analysis_config',
  ];
  const defaultContent =
      '# Windows only: lets Bazel create real symlinks instead of copies.\n'
      'startup --windows_enable_symlinks\n'
      '\n'
      '# Analyze and format-check every Dart target a test run names, under\n'
      '# //:analysis_config.\n'
      'test --aspects=@rules_dart//dart:analyze.bzl%dart_analyze\n'
      'test --output_groups=+dart_analyze\n'
      'test --output_groups=+dart_format\n'
      'common --@rules_dart//dart:analysis_config=//:analysis_config\n'
      '\n'
      '# Optional local overrides (ignored if missing).\n'
      'try-import %workspace%/.bazelrc.user\n';
  planBazelRc(
    layout.workspaceRoot,
    existing: layout.bazelRcContent,
    defaultContent: defaultContent,
    requiredLines: const <String>[
      'startup --windows_enable_symlinks',
      ...analysisLines,
    ],
    reason: 'Enable Dart analysis and formatting checks in .bazelrc.',
    creates: creates,
    additions: additions,
  );
}

bool _planDartBuildFiles(
  DartProjectLayout layout, {
  required String hubName,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final String? includePackageName = layout.analysisOptionsContent == null
      ? null
      : analysisOptionsIncludePackage(layout.analysisOptionsContent!);

  final analysisOptionDeps = <String>[
    if (includePackageName != null) '@$hubName//:$includePackageName',
  ];

  if (layout.isSubfolder) {
    final bool rootHasGazelle = _planRootDartBuild(
      layout,
      hubName: hubName,
      analysisOptionsLabel: '//${layout.packagePrefix}:analysis_options',
      creates: creates,
      additions: additions,
    );
    _planSubprojectDartBuild(
      layout,
      hubName: hubName,
      analysisOptionDeps: analysisOptionDeps,
      creates: creates,
      additions: additions,
    );
    return rootHasGazelle;
  }

  final String? rootBuild = layout.rootBuildContent;
  if (rootBuild == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, 'BUILD.bazel'),
        displayPath: 'BUILD.bazel',
        content: _renderDartBuildBazel(
          hubName: hubName,
          analysisOptionDeps: analysisOptionDeps,
          analysisOptionsLabel: ':analysis_options',
        ),
      ),
    );
    return true;
  }

  final String stripped = stripStarlarkComments(rootBuild);
  final bool hasGazelleRule = RegExp(r'\bgazelle\s*\(').hasMatch(stripped);
  final bool needsExports = !exportsLockFile(stripped);
  final bool needsAnalysisOptions = !_hasRuleCall(
    stripped,
    'dart_analysis_options',
  );
  final bool needsAnalysisConfig = !_hasRuleCall(
    stripped,
    'dart_analysis_config',
  );
  final bool needsFormat = !_hasRuleCall(stripped, 'dart_format');
  final gazelleLoad = <String>[
    if (!hasGazelleRule &&
        !_isSymbolLoaded(stripped, '@gazelle//:def.bzl', 'gazelle'))
      'gazelle',
    if (!hasGazelleRule &&
        !_isSymbolLoaded(stripped, '@gazelle//:def.bzl', 'gazelle_binary'))
      'gazelle_binary',
  ];
  final dartLoad = <String>[
    if (needsAnalysisOptions &&
        !_isSymbolLoaded(
          stripped,
          '@rules_dart//dart:defs.bzl',
          'dart_analysis_options',
        ))
      'dart_analysis_options',
    if (needsAnalysisConfig &&
        !_isSymbolLoaded(
          stripped,
          '@rules_dart//dart:defs.bzl',
          'dart_analysis_config',
        ))
      'dart_analysis_config',
    if (needsFormat &&
        !_isSymbolLoaded(stripped, '@rules_dart//dart:defs.bzl', 'dart_format'))
      'dart_format',
  ];
  final missingParts = <String>[
    if (gazelleLoad.isNotEmpty)
      'load("@gazelle//:def.bzl", ${gazelleLoad.map((String s) => '"$s"').join(', ')})',
    if (dartLoad.isNotEmpty)
      'load("@rules_dart//dart:defs.bzl", ${dartLoad.map((String s) => '"$s"').join(', ')})',
    if (hubName != defaultDartHubName &&
        !rootBuild.contains('gazelle:dart_pub_deps_repo'))
      '# gazelle:dart_pub_deps_repo $hubName',
    if (!hasGazelleRule) _renderGazelleBlocks(),
    if (needsExports) 'exports_files(["pubspec.lock"])',
    if (needsAnalysisOptions) _renderAnalysisOptionsBlock(analysisOptionDeps),
    if (needsAnalysisConfig) _renderAnalysisConfigBlock(':analysis_options'),
    if (needsFormat) 'dart_format(name = "format")',
  ];
  if (missingParts.isNotEmpty) {
    additions.add(
      ExistingFileAddition(
        displayPath: 'BUILD.bazel',
        reason: 'Configure Gazelle, analysis, and formatting in BUILD.bazel.',
        snippet: missingParts.join('\n\n'),
      ),
    );
  }
  return hasGazelleRule && !needsExports && missingParts.isEmpty;
}

bool _planRootDartBuild(
  DartProjectLayout layout, {
  required String hubName,
  required String analysisOptionsLabel,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final String? rootBuild = layout.rootBuildContent;
  if (rootBuild == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.workspaceRoot, 'BUILD.bazel'),
        displayPath: 'BUILD.bazel',
        content: _renderDartRootBuildBazel(
          hubName: hubName,
          analysisOptionsLabel: analysisOptionsLabel,
        ),
      ),
    );
    return true;
  }
  final String stripped = stripStarlarkComments(rootBuild);
  final bool hasGazelleRule = RegExp(r'\bgazelle\s*\(').hasMatch(stripped);
  final bool needsAnalysisConfig = !_hasRuleCall(
    stripped,
    'dart_analysis_config',
  );
  final bool needsFormat = !_hasRuleCall(stripped, 'dart_format');
  final gazelleLoad = <String>[
    if (!hasGazelleRule &&
        !_isSymbolLoaded(stripped, '@gazelle//:def.bzl', 'gazelle'))
      'gazelle',
    if (!hasGazelleRule &&
        !_isSymbolLoaded(stripped, '@gazelle//:def.bzl', 'gazelle_binary'))
      'gazelle_binary',
  ];
  final dartLoad = <String>[
    if (needsAnalysisConfig &&
        !_isSymbolLoaded(
          stripped,
          '@rules_dart//dart:defs.bzl',
          'dart_analysis_config',
        ))
      'dart_analysis_config',
    if (needsFormat &&
        !_isSymbolLoaded(stripped, '@rules_dart//dart:defs.bzl', 'dart_format'))
      'dart_format',
  ];
  final missingParts = <String>[
    if (gazelleLoad.isNotEmpty)
      'load("@gazelle//:def.bzl", ${gazelleLoad.map((String s) => '"$s"').join(', ')})',
    if (dartLoad.isNotEmpty)
      'load("@rules_dart//dart:defs.bzl", ${dartLoad.map((String s) => '"$s"').join(', ')})',
    if (hubName != defaultDartHubName &&
        !rootBuild.contains('gazelle:dart_pub_deps_repo'))
      '# gazelle:dart_pub_deps_repo $hubName',
    if (!hasGazelleRule) _renderGazelleBlocks(),
    if (needsAnalysisConfig) _renderAnalysisConfigBlock(analysisOptionsLabel),
    if (needsFormat) 'dart_format(name = "format")',
  ];
  if (missingParts.isNotEmpty) {
    additions.add(
      ExistingFileAddition(
        displayPath: 'BUILD.bazel',
        reason: 'Configure Gazelle, analysis, and formatting in BUILD.bazel.',
        snippet: missingParts.join('\n\n'),
      ),
    );
  }
  return hasGazelleRule && missingParts.isEmpty;
}

void _planSubprojectDartBuild(
  DartProjectLayout layout, {
  required String hubName,
  required List<String> analysisOptionDeps,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final displayPath = '${layout.packagePrefix}/BUILD.bazel';
  final String? existing = layout.projectBuildContent;
  final nonDefaultHub = hubName != defaultDartHubName;
  if (existing == null) {
    final buffer = StringBuffer();
    buffer.writeln(
      'load("@rules_dart//dart:defs.bzl", "dart_analysis_options")',
    );
    buffer.writeln();
    if (nonDefaultHub) {
      buffer.writeln('# gazelle:dart_pub_deps_repo $hubName');
    }
    if (nonDefaultHub) {
      buffer.writeln();
    }
    buffer.writeln('exports_files(["pubspec.lock"])');
    buffer.writeln();
    buffer.writeln(_renderAnalysisOptionsBlock(analysisOptionDeps));
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(layout.projectDir, 'BUILD.bazel'),
        displayPath: displayPath,
        content: buffer.toString(),
      ),
    );
    return;
  }
  final String stripped = stripStarlarkComments(existing);
  final bool needsAnalysisOptions = !_hasRuleCall(
    stripped,
    'dart_analysis_options',
  );
  final parts = <String>[
    if (needsAnalysisOptions &&
        !_isSymbolLoaded(
          stripped,
          '@rules_dart//dart:defs.bzl',
          'dart_analysis_options',
        ))
      'load("@rules_dart//dart:defs.bzl", "dart_analysis_options")',
    if (nonDefaultHub && !existing.contains('gazelle:dart_pub_deps_repo'))
      '# gazelle:dart_pub_deps_repo $hubName',
    if (!exportsLockFile(stripped)) 'exports_files(["pubspec.lock"])',
    if (needsAnalysisOptions) _renderAnalysisOptionsBlock(analysisOptionDeps),
  ];
  if (parts.isNotEmpty) {
    additions.add(
      ExistingFileAddition(
        displayPath: displayPath,
        reason: 'Expose pubspec.lock and analysis options for this subproject.',
        snippet: parts.join('\n\n'),
      ),
    );
  }
}

String _renderDartBuildBazel({
  required String hubName,
  required List<String> analysisOptionDeps,
  required String analysisOptionsLabel,
}) {
  final buffer = StringBuffer();
  buffer.writeln('load("@gazelle//:def.bzl", "gazelle", "gazelle_binary")');
  buffer.writeln(
    'load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options", "dart_format")',
  );
  buffer.writeln();
  if (hubName != defaultDartHubName) {
    buffer.writeln('# gazelle:dart_pub_deps_repo $hubName');
    buffer.writeln();
  }
  buffer.writeln('exports_files(["pubspec.lock"])');
  buffer.writeln();
  buffer.write(_renderGazelleBlocks());
  buffer.writeln();
  buffer.writeln(_renderAnalysisOptionsBlock(analysisOptionDeps));
  buffer.writeln();
  buffer.writeln(_renderAnalysisConfigBlock(analysisOptionsLabel));
  buffer.writeln();
  buffer.writeln('dart_format(name = "format")');
  return buffer.toString();
}

String _renderDartRootBuildBazel({
  required String hubName,
  required String analysisOptionsLabel,
}) {
  final buffer = StringBuffer();
  buffer.writeln('load("@gazelle//:def.bzl", "gazelle", "gazelle_binary")');
  buffer.writeln(
    'load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_format")',
  );
  buffer.writeln();
  if (hubName != defaultDartHubName) {
    buffer.writeln('# gazelle:dart_pub_deps_repo $hubName');
    buffer.writeln();
  }
  buffer.write(_renderGazelleBlocks());
  buffer.writeln();
  buffer.writeln(_renderAnalysisConfigBlock(analysisOptionsLabel));
  buffer.writeln();
  buffer.writeln('dart_format(name = "format")');
  return buffer.toString();
}

String _renderGazelleBlocks() {
  final buffer = StringBuffer();
  buffer.writeln('gazelle_binary(');
  buffer.writeln('    name = "gazelle_bin",');
  buffer.writeln('    languages = [');
  buffer.writeln('        "@rules_dart//gazelle/dart",');
  buffer.writeln('    ],');
  buffer.writeln('    tags = ["manual"],');
  buffer.writeln(')');
  buffer.writeln();
  buffer.writeln('gazelle(');
  buffer.writeln('    name = "gazelle",');
  buffer.writeln('    gazelle = "gazelle_bin",');
  buffer.writeln('    tags = ["manual"],');
  buffer.writeln(')');
  return buffer.toString();
}

String _renderAnalysisOptionsBlock(List<String> deps) {
  final buffer = StringBuffer();
  buffer.writeln('dart_analysis_options(');
  buffer.writeln('    name = "analysis_options",');
  buffer.writeln('    src = "analysis_options.yaml",');
  if (deps.isNotEmpty) {
    buffer.writeln(
      '    deps = [${deps.map((String d) => '"$d"').join(', ')}],',
    );
  }
  buffer.writeln(')');
  return buffer.toString();
}

String _renderAnalysisConfigBlock(String optionsLabel) {
  return 'dart_analysis_config(\n'
      '    name = "analysis_config",\n'
      '    options = ["$optionsLabel"],\n'
      ')\n';
}

bool _hasRuleCall(String stripped, String ruleName) =>
    RegExp('\\b${RegExp.escape(ruleName)}\\s*\\(').hasMatch(stripped);

bool _isSymbolLoaded(String stripped, String bzlLabel, String symbol) {
  final pattern = RegExp(
    'load\\s*\\(\\s*["\x27]${RegExp.escape(bzlLabel)}["\x27]\\s*,[^)]*["\x27]${RegExp.escape(symbol)}["\x27]',
    dotAll: true,
  );
  return pattern.hasMatch(stripped);
}

String _renderDartModuleBazel(
  DartProjectLayout layout, {
  required String hubName,
}) {
  final String moduleName = sanitizeIdentifier(
    layout.packageName,
    fallback: 'dart_app',
  );
  final buffer = StringBuffer();
  buffer.writeln('module(name = "$moduleName")');
  buffer.writeln();
  buffer.writeln(
    '# Add the ai_rules_dart archive_override block from the rules_dart',
  );
  buffer.writeln('# release notes until published on BCR.');
  buffer.writeln(
    'bazel_dep(name = "ai_rules_dart", version = "$defaultRulesDartVersion", repo_name = "rules_dart")',
  );
  buffer.writeln(
    'bazel_dep(name = "gazelle", version = "$defaultGazelleVersion")',
  );
  buffer.writeln();
  buffer.writeln(
    'dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")',
  );
  buffer.writeln('dart.toolchain(dart_version = "$defaultDartVersion")');
  buffer.writeln('use_repo(dart, "dart_toolchains")');
  buffer.writeln();
  buffer.writeln('register_toolchains("@dart_toolchains//:all")');
  buffer.writeln();
  buffer.writeln(
    'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")',
  );
  buffer.writeln('pub.from_lock(');
  buffer.writeln('    name = "$hubName",');
  buffer.writeln('    lock = "${layout.lockLabel}",');
  buffer.writeln(')');
  if (layout.pubspec.workspaceMembers.isNotEmpty) {
    buffer.writeln('pub.project(lock = "${layout.lockLabel}")');
  }
  buffer.writeln('use_repo(pub, "$hubName")');
  return buffer.toString();
}

class _DartModuleInspection {
  const _DartModuleInspection({
    required this.hubName,
    required this.hasRulesDartDep,
    required this.hasDartExtension,
    required this.hasDartToolchains,
    required this.readyForGazelle,
    required this.missingSummary,
    required this.missingSnippet,
  });

  final String hubName;
  final bool hasRulesDartDep;
  final bool hasDartExtension;
  final bool hasDartToolchains;
  final bool readyForGazelle;
  final String missingSummary;
  final String missingSnippet;
}

_DartModuleInspection _inspectDartModule(DartProjectLayout layout) {
  final String? raw = layout.moduleBazelContent;
  if (raw == null) {
    return const _DartModuleInspection(
      hubName: defaultDartHubName,
      hasRulesDartDep: false,
      hasDartExtension: false,
      hasDartToolchains: false,
      readyForGazelle: false,
      missingSummary: '',
      missingSnippet: '',
    );
  }

  final String stripped = stripStarlarkComments(raw);
  final bool hasRulesDartDep = _hasBazelDep(stripped, 'ai_rules_dart');
  final bool hasGazelleDep = _hasBazelDep(stripped, 'gazelle');

  final Match? dartExtMatch = RegExp(
    r'(\w+)\s*=\s*use_extension\s*\(\s*["\x27]@rules_dart//dart:extensions\.bzl["\x27]\s*,\s*["\x27]dart["\x27]\s*\)',
  ).firstMatch(stripped);
  final hasDartExt = dartExtMatch != null;
  final String dartVar = dartExtMatch?.group(1) ?? 'dart';
  final bool hasToolchain = RegExp(
    '${RegExp.escape(dartVar)}\\.toolchain\\s*\\(',
  ).hasMatch(stripped);
  final Set<String> dartRepos = extractUseRepos(stripped, dartVar);
  final bool hasDartToolchains =
      dartRepos.contains('dart_toolchains') &&
      RegExp(
        r'register_toolchains\s*\([^)]*dart_toolchains',
        dotAll: true,
      ).hasMatch(stripped);

  final Match? pubExtMatch = RegExp(
    r'(\w+)\s*=\s*use_extension\s*\(\s*["\x27]@rules_dart//dart/pub:extensions\.bzl["\x27]\s*,\s*["\x27]pub["\x27]\s*\)',
  ).firstMatch(stripped);
  final hasPubExt = pubExtMatch != null;
  final String pubVar = pubExtMatch?.group(1) ?? 'pub';

  final List<_DartFromLockDecl> decls = _extractDartFromLockDecls(
    stripped,
    pubVar,
  );
  final String? matchingHub = _findDartHubForLock(
    decls,
    layout.lockLabel,
    isRoot: !layout.isSubfolder,
  );
  final hasPubForLock = matchingHub != null;
  final String hubName =
      matchingHub ?? _pickDartHubName(layout, decls, pubVar, stripped);
  final Set<String> pubRepos = extractUseRepos(stripped, pubVar);
  final bool hasPubUseRepo = pubRepos.contains(hubName);

  final bool hasPubProject =
      layout.pubspec.workspaceMembers.isEmpty ||
      RegExp(
        '${RegExp.escape(pubVar)}\\.project\\s*\\([^)]*lock\\s*=\\s*["\x27]${RegExp.escape(layout.lockLabel)}["\x27]',
        dotAll: true,
      ).hasMatch(stripped);

  final lines = <String>[];
  final missingLabels = <String>[];
  if (!hasRulesDartDep) {
    lines.add(
      'bazel_dep(name = "ai_rules_dart", version = "$defaultRulesDartVersion", repo_name = "rules_dart")',
    );
    missingLabels.add('ai_rules_dart');
  }
  if (!hasGazelleDep) {
    lines.add(
      'bazel_dep(name = "gazelle", version = "$defaultGazelleVersion")',
    );
    missingLabels.add('gazelle');
  }
  if (!hasDartExt) {
    lines.add(
      'dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")',
    );
    missingLabels.add('dart extension');
  }
  if (!hasToolchain) {
    lines.add('$dartVar.toolchain(dart_version = "$defaultDartVersion")');
    missingLabels.add('$dartVar.toolchain');
  }
  if (!dartRepos.contains('dart_toolchains')) {
    lines.add('use_repo($dartVar, "dart_toolchains")');
    missingLabels.add('dart_toolchains');
  }
  if (!RegExp(
    r'register_toolchains\s*\([^)]*dart_toolchains',
    dotAll: true,
  ).hasMatch(stripped)) {
    lines.add('register_toolchains("@dart_toolchains//:all")');
    missingLabels.add('register_toolchains');
  }
  if (!hasPubExt) {
    lines.add(
      'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")',
    );
    missingLabels.add('pub extension');
  }
  if (!hasPubForLock) {
    lines.add('$pubVar.from_lock(');
    lines.add('    name = "$hubName",');
    lines.add('    lock = "${layout.lockLabel}",');
    lines.add(')');
    missingLabels.add('$pubVar.from_lock');
  }
  if (!hasPubProject) {
    lines.add('$pubVar.project(lock = "${layout.lockLabel}")');
    missingLabels.add('$pubVar.project');
  }
  if (!hasPubUseRepo) {
    lines.add('use_repo($pubVar, "$hubName")');
    missingLabels.add('use_repo ($hubName)');
  }

  final bool readyForGazelle =
      hasRulesDartDep &&
      hasGazelleDep &&
      hasDartExt &&
      hasToolchain &&
      hasDartToolchains &&
      hasPubExt &&
      hasPubForLock &&
      hasPubUseRepo &&
      hasPubProject;

  return _DartModuleInspection(
    hubName: hubName,
    hasRulesDartDep: hasRulesDartDep,
    hasDartExtension: hasDartExt,
    hasDartToolchains: hasDartToolchains,
    readyForGazelle: readyForGazelle,
    missingSummary: missingLabels.isEmpty
        ? ''
        : 'Add missing declarations (${missingLabels.join(', ')}).',
    missingSnippet: lines.join('\n'),
  );
}

bool _hasBazelDep(String stripped, String name) {
  return RegExp(
    'bazel_dep\\s*\\([^)]*name\\s*=\\s*["\x27]${RegExp.escape(name)}["\x27]',
    dotAll: true,
  ).hasMatch(stripped);
}

class _DartFromLockDecl {
  const _DartFromLockDecl({required this.name, required this.lock});

  final String name;
  final String lock;
}

List<_DartFromLockDecl> _extractDartFromLockDecls(
  String stripped,
  String pubVar,
) {
  final result = <_DartFromLockDecl>[];
  final pattern = RegExp('${RegExp.escape(pubVar)}\\.from_lock\\s*\\(');
  for (final Match match in pattern.allMatches(stripped)) {
    final String? body = balancedParenBody(stripped, match.end - 1);
    if (body == null) continue;
    final Match? nameMatch = RegExp(r'name\s*=\s*["\x27]([^"\x27]+)["\x27]')
        .firstMatch(body);
    final Match? lockMatch = RegExp(r'lock\s*=\s*["\x27]([^"\x27]+)["\x27]')
        .firstMatch(body);
    if (nameMatch != null && lockMatch != null) {
      result.add(
        _DartFromLockDecl(name: nameMatch.group(1)!, lock: lockMatch.group(1)!),
      );
    }
  }
  return result;
}

String? _findDartHubForLock(
  List<_DartFromLockDecl> decls,
  String lockLabel, {
  required bool isRoot,
}) {
  for (final decl in decls) {
    if (decl.lock == lockLabel) return decl.name;
    if (isRoot && decl.lock == 'pubspec.lock') return decl.name;
  }
  return null;
}

String _pickDartHubName(
  DartProjectLayout layout,
  List<_DartFromLockDecl> decls,
  String pubVar,
  String stripped,
) {
  final usedNames = <String>{for (final _DartFromLockDecl d in decls) d.name};
  // Also reserve hubs declared for other locks if present.
  for (final Match match in RegExp(
    '${RegExp.escape(pubVar)}\\.from_lock\\s*\\(',
  ).allMatches(stripped)) {
    final String? body = balancedParenBody(stripped, match.end - 1);
    if (body == null) continue;
    final Match? nameMatch = RegExp(r'name\s*=\s*["\x27]([^"\x27]+)["\x27]')
        .firstMatch(body);
    if (nameMatch != null) usedNames.add(nameMatch.group(1)!);
  }
  if (!usedNames.contains(defaultDartHubName)) return defaultDartHubName;
  final base =
      '${sanitizeIdentifier(layout.packageName, fallback: 'dart_app')}_deps';
  if (!usedNames.contains(base)) return base;
  var index = 2;
  while (usedNames.contains('${base}_$index')) {
    index++;
  }
  return '${base}_$index';
}

/// Runs the Dart `init` command and returns an exit code.
Future<int> runDartInit(
  List<String> args, {
  required String rulesDartRepoName,
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  String? fallbackCwd,
  CommandRunner? commandRunner,
}) async {
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final Map<String, String> env = environment ?? Platform.environment;
  final CommandRunner runner = commandRunner ?? _defaultCommandRunner;

  final DartInitOptions options;
  try {
    options = DartInitOptions.parse(
      args,
      environment: env,
      fallbackCwd: fallbackCwd ?? Directory.current.path,
    );
  } on InitUsageException catch (e) {
    stderrSink.writeln('init: ${e.message}');
    stderrSink.writeln();
    stderrSink.writeln('Usage: bazel run @rules_dart//dart:init -- [options]');
    stderrSink.writeln(e.usage);
    return 2;
  }

  if (options.help) {
    stdoutSink.writeln('Usage: bazel run @rules_dart//dart:init -- [options]');
    stdoutSink.writeln();
    stdoutSink.writeln(DartInitOptions.usageText());
    return 0;
  }

  final DartProjectLayout layout;
  try {
    layout = inspectDartProject(options.cwd);
  } on InitProjectException catch (e) {
    stderrSink.writeln('init: ${e.message}');
    return 1;
  }

  final DartInitPlan plan = buildDartInitPlan(layout);
  final String repoPrefix = rulesDartPrefixFor(rulesDartRepoName);
  final pubArgs = <String>[
    'run',
    '$repoPrefix//dart',
    '--',
    'pub',
    'get',
    if (layout.isSubfolder) ...<String>['-C', layout.packagePrefix],
  ];
  final gazelleArgs = <String>[
    'run',
    plan.gazelleTargetLabel,
    if (layout.isSubfolder) ...<String>['--', layout.packagePrefix],
  ];

  if (options.dryRun) {
    _printDartDryRun(
      stdoutSink,
      layout: layout,
      plan: plan,
      options: options,
      pubArgs: pubArgs,
      gazelleArgs: gazelleArgs,
    );
    return 0;
  }

  plan.files.write(stdoutSink);

  bool hasLock = layout.hasPubspecLock;
  if (!hasLock && options.runPub && plan.canRunPubGet) {
    stdoutSink.writeln();
    stdoutSink.writeln('Running: ${options.bazel} ${pubArgs.join(' ')}');
    final CommandResult pubResult = await runner(
      options.bazel,
      pubArgs,
      workingDirectory: layout.workspaceRoot,
    );
    if (pubResult.exitCode != 0) {
      stderrSink.writeln(
        'init: `${options.bazel} ${pubArgs.join(' ')}` exited with '
        '${pubResult.exitCode}.',
      );
      return pubResult.exitCode;
    }
    hasLock = File(p.join(layout.projectDir, 'pubspec.lock')).existsSync();
  }

  var ranGazelle = false;
  if (hasLock && options.runGazelle && plan.gazellePreconditionsMet) {
    stdoutSink.writeln();
    stdoutSink.writeln('Running: ${options.bazel} ${gazelleArgs.join(' ')}');
    final CommandResult gazelleResult = await runner(
      options.bazel,
      gazelleArgs,
      workingDirectory: layout.workspaceRoot,
    );
    if (gazelleResult.exitCode != 0) {
      stderrSink.writeln(
        'init: `${options.bazel} ${gazelleArgs.join(' ')}` exited with '
        '${gazelleResult.exitCode}.',
      );
      return gazelleResult.exitCode;
    }
    ranGazelle = true;
  }

  if (plan.files.isEmpty && hasLock && !ranGazelle) {
    stdoutSink.writeln('Everything is already initialized.');
  }

  _printDartWarnings(stdoutSink, plan.warnings);

  _printDartNextCommands(
    stdoutSink,
    layout: layout,
    plan: plan,
    options: options,
    hasLock: hasLock,
    ranGazelle: ranGazelle,
    pubArgs: pubArgs,
    gazelleArgs: gazelleArgs,
  );
  return 0;
}

/// Alias for [runDartInit], matching the Flutter initializer's entry point.
Future<int> runInit(
  List<String> args, {
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  String? fallbackCwd,
  CommandRunner? commandRunner,
  String rulesDartRepoName = '',
}) => runDartInit(
  args,
  out: out,
  err: err,
  environment: environment,
  fallbackCwd: fallbackCwd,
  commandRunner: commandRunner,
  rulesDartRepoName: rulesDartRepoName,
);

void _printDartDryRun(
  StringSink out, {
  required DartProjectLayout layout,
  required DartInitPlan plan,
  required DartInitOptions options,
  required List<String> pubArgs,
  required List<String> gazelleArgs,
}) {
  out.writeln('Dry run in ${layout.projectDir} (no files written):');
  if (layout.isSubfolder) {
    out.writeln(
      'Workspace root: ${layout.workspaceRoot} (${layout.packagePrefix})',
    );
  }
  if (plan.files.isEmpty && layout.hasPubspecLock) {
    out.writeln('Everything is already initialized.');
  }

  plan.files.printDryRun(out);

  if (!layout.hasPubspecLock && options.runPub) {
    out.writeln();
    out.writeln(
      plan.canRunPubGet
          ? 'Would run: ${options.bazel} ${pubArgs.join(' ')}'
          : 'pubspec.lock is missing; run: ${options.bazel} ${pubArgs.join(' ')}',
    );
  }
  final bool willHaveLock =
      layout.hasPubspecLock || (options.runPub && plan.canRunPubGet);
  if (willHaveLock && options.runGazelle && plan.gazellePreconditionsMet) {
    out.writeln('Would run: ${options.bazel} ${gazelleArgs.join(' ')}');
  }

  _printDartWarnings(out, plan.warnings);

  _printDartNextCommands(
    out,
    layout: layout,
    plan: plan,
    options: options,
    hasLock: layout.hasPubspecLock,
    ranGazelle: false,
    pubArgs: pubArgs,
    gazelleArgs: gazelleArgs,
  );
}

void _printDartWarnings(StringSink out, List<String> warnings) {
  if (warnings.isEmpty) return;
  out.writeln();
  for (final warning in warnings) {
    out.writeln('Warning: $warning');
  }
}

void _printDartNextCommands(
  StringSink out, {
  required DartProjectLayout layout,
  required DartInitPlan plan,
  required DartInitOptions options,
  required bool hasLock,
  required bool ranGazelle,
  required List<String> pubArgs,
  required List<String> gazelleArgs,
}) {
  out.writeln();
  out.writeln('Next commands:');
  if (plan.moduleCreatedFromTemplate) {
    out.writeln(
      '  1. Add the ai_rules_dart archive_override block from the release '
      'notes to MODULE.bazel',
    );
  }
  if (plan.files.additions.isNotEmpty) {
    final prefix = plan.moduleCreatedFromTemplate ? '  2.' : '  #';
    out.writeln(
      '$prefix Apply the snippets above to: '
      '${plan.files.additions.map((ExistingFileAddition a) => a.displayPath).join(', ')}',
    );
  }
  if (!hasLock && (!plan.canRunPubGet || !options.runPub || options.dryRun)) {
    out.writeln('  ${options.bazel} ${pubArgs.join(' ')}');
  }
  if (!ranGazelle &&
      (plan.needsManualGazelleRun || !options.runGazelle || options.dryRun)) {
    out.writeln('  ${options.bazel} ${gazelleArgs.join(' ')}');
  }
  final testTarget = layout.isSubfolder
      ? '//${layout.packagePrefix}/...'
      : '//...';
  out.writeln('  ${options.bazel} test $testTarget');
}

Future<CommandResult> _defaultCommandRunner(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
}) async {
  final Process process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: Map<String, String>.of(Platform.environment),
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  return CommandResult(exitCode: await process.exitCode);
}
