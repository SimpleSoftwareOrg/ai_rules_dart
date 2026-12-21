/// Common command-line options and planning helpers for project initializers.
library;

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:rules_dart_init/src/defaults.dart';
import 'package:rules_dart_init/src/files.dart';
import 'package:rules_dart_init/src/starlark.dart';
import 'package:yaml/yaml.dart';

/// Raised when invalid CLI flags or arguments are passed.
class InitUsageException implements Exception {
  /// Creates an [InitUsageException].
  const InitUsageException(this.message, this.usage);

  /// Error detail.
  final String message;

  /// CLI usage summary.
  final String usage;
}

/// Options shared by the Dart and Flutter initializers.
class CommonInitOptions {
  /// Creates [CommonInitOptions].
  const CommonInitOptions({
    required this.cwd,
    required this.bazel,
    required this.dryRun,
    required this.runPub,
    required this.runGazelle,
    required this.help,
  });

  /// Project directory containing `pubspec.yaml`.
  final String cwd;

  /// Bazel executable name or path.
  final String bazel;

  /// Whether to preview changes and commands without modifying files.
  final bool dryRun;

  /// Whether to run pub get when `pubspec.lock` is missing.
  final bool runPub;

  /// Whether to run `//:gazelle` when the workspace configures Gazelle.
  final bool runGazelle;

  /// Whether `--help` was requested.
  final bool help;
}

/// Adds the common initializer flags to [parser].
void addCommonInitOptions(
  ArgParser parser, {
  required String cwdHelp,
  required String pubHelp,
  required String gazelleHelp,
}) {
  parser
    ..addFlag(
      'dry-run',
      abbr: 'n',
      negatable: false,
      help: 'Print the file plan and diffs without writing files or running Bazel.',
    )
    ..addOption('cwd', valueHelp: 'path', help: cwdHelp)
    ..addOption(
      'bazel',
      valueHelp: 'path',
      help: r'Bazel executable (defaults to $BAZEL, then `bazel`).',
    )
    ..addFlag('pub', defaultsTo: true, help: pubHelp)
    ..addFlag('gazelle', defaultsTo: true, help: gazelleHelp)
    ..addFlag(
      'help',
      abbr: 'h',
      negatable: false,
      help: 'Show this help message.',
    );
}

/// Parses the common initializer flags from [results].
CommonInitOptions parseCommonInitOptions(
  ArgResults results, {
  required Map<String, String> environment,
  required String fallbackCwd,
}) {
  final cwdArg = results['cwd'] as String?;
  final String? buildWorkingDir = environment['BUILD_WORKING_DIRECTORY'];
  final String resolvedCwd = (cwdArg != null && cwdArg.isNotEmpty)
      ? cwdArg
      : (buildWorkingDir != null && buildWorkingDir.isNotEmpty)
      ? buildWorkingDir
      : fallbackCwd;

  final bazelArg = results['bazel'] as String?;
  final String? bazelEnv = environment['BAZEL'];
  final String resolvedBazel = (bazelArg != null && bazelArg.isNotEmpty)
      ? bazelArg
      : (bazelEnv != null && bazelEnv.isNotEmpty)
      ? bazelEnv
      : 'bazel';

  return CommonInitOptions(
    cwd: resolvedCwd,
    bazel: resolvedBazel,
    dryRun: results['dry-run'] as bool,
    runPub: results['pub'] as bool,
    runGazelle: results['gazelle'] as bool,
    help: results['help'] as bool,
  );
}

/// Plans `.bazelversion`, creating it or printing the required version.
void planBazelVersion(
  String workspaceRoot, {
  required String? existing,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
  String moduleName = 'rules_flutter',
}) {
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(workspaceRoot, '.bazelversion'),
        displayPath: '.bazelversion',
        content: '$defaultBazelVersion\n',
      ),
    );
    return;
  }

  final String trimmed = existing.trim();
  if (trimmed.isEmpty || !_isBazel9OrNewer(trimmed)) {
    additions.add(
      ExistingFileAddition(
        displayPath: '.bazelversion',
        reason: '$moduleName requires Bazel $defaultBazelVersion or newer.',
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

/// Plans `.gitignore`, creating it or printing `/bazel-*`.
void planGitignore(
  String workspaceRoot, {
  required String? existing,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(workspaceRoot, '.gitignore'),
        displayPath: '.gitignore',
        content: '/bazel-*\n',
      ),
    );
    return;
  }

  final bool hasBazelIgnore = nonCommentLines(existing).any((String line) {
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

/// Plans `.bazelrc`, creating it or printing the missing lines.
void planBazelRc(
  String workspaceRoot, {
  required String? existing,
  required String defaultContent,
  required List<String> requiredLines,
  required String reason,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(workspaceRoot, '.bazelrc'),
        displayPath: '.bazelrc',
        content: defaultContent,
      ),
    );
    return;
  }

  final List<String> activeLines = nonCommentLines(existing);
  final missing = <String>[
    for (final String line in requiredLines)
      if (!activeLines.any((String active) => active.contains(line))) line,
  ];
  if (missing.isNotEmpty) {
    additions.add(
      ExistingFileAddition(
        displayPath: '.bazelrc',
        reason: reason,
        snippet: missing.join('\n'),
      ),
    );
  }
}

/// Plans `analysis_options.yaml`, creating it or printing the missing
/// `analyzer: exclude:` snippet.
void planAnalysisOptions({
  required String projectDir,
  required String displayPath,
  required String? existing,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
  String? includeLine,
}) {
  if (existing == null) {
    final buffer = StringBuffer();
    if (includeLine != null && includeLine.isNotEmpty) {
      buffer.writeln(includeLine);
      buffer.writeln();
    }
    buffer.writeln('analyzer:');
    buffer.writeln('  exclude:');
    buffer.writeln('    - "bazel-*/**"');
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(projectDir, 'analysis_options.yaml'),
        displayPath: displayPath,
        content: buffer.toString(),
      ),
    );
    return;
  }

  final AnalysisExcludeStatus status = checkAnalysisExclude(existing);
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

/// The state of `analyzer: exclude:` in an `analysis_options.yaml`.
class AnalysisExcludeStatus {
  /// Creates an [AnalysisExcludeStatus].
  const AnalysisExcludeStatus({
    required this.hasAnalyzerSection,
    required this.hasAnalyzerExcludeSection,
    required this.hasBazelExclude,
  });

  /// Whether an `analyzer:` mapping exists.
  final bool hasAnalyzerSection;

  /// Whether `analyzer: exclude:` is a list.
  final bool hasAnalyzerExcludeSection;

  /// Whether the exclude list already ignores Bazel output symlinks.
  final bool hasBazelExclude;
}

/// Inspects [content] for an existing Bazel output exclusion.
AnalysisExcludeStatus checkAnalysisExclude(String content) {
  const none = AnalysisExcludeStatus(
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
    return const AnalysisExcludeStatus(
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
  return AnalysisExcludeStatus(
    hasAnalyzerSection: true,
    hasAnalyzerExcludeSection: true,
    hasBazelExclude: hasBazel,
  );
}

/// Reads the `include: package:<name>/...` package from [analysisOptions].
String? analysisOptionsIncludePackage(String analysisOptions) {
  final Match? match = RegExp(
    r'^\s*include:\s*package:([A-Za-z0-9_]+)/',
    multiLine: true,
  ).firstMatch(analysisOptions);
  return match?.group(1);
}

/// Whether [content] is a formatting file with a Bazel exclude already.
bool hasBazelAnalysisExclude(String content) =>
    checkAnalysisExclude(content).hasBazelExclude;

/// Returns whether [content] has a non-empty line containing [text].
bool hasLineContaining(String content, String text) =>
    nonCommentLines(content).any((String line) => line.contains(text));
