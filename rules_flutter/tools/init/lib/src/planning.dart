/// Workspace scaffold planning helpers for the Flutter project initializer.
library;

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/src/defaults.dart';
import 'package:rules_flutter_init/src/files.dart';
import 'package:rules_flutter_init/src/starlark.dart';
import 'package:yaml/yaml.dart';

/// Plans `.bazelversion`, creating it or printing the required version.
void planBazelVersion(
  String workspaceRoot, {
  required String? existing,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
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

/// Plans `.gitignore`, creating it or printing the missing patterns.
///
/// `.bazelrc.user` is suggested for an existing `.gitignore` only when the
/// `.bazelrc` ([bazelRcContent], or the one `init` creates) names it.
void planGitignore(
  String workspaceRoot, {
  required String? existing,
  required String? bazelRcContent,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  final bool usesUserBazelRc =
      bazelRcContent == null ||
      nonCommentLines(
        bazelRcContent,
      ).any((String line) => line.contains('.bazelrc.user'));
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(workspaceRoot, '.gitignore'),
        displayPath: '.gitignore',
        content: '/bazel-*\n${usesUserBazelRc ? '.bazelrc.user\n' : ''}',
      ),
    );
    return;
  }

  final patterns = <String>{
    for (final String line in nonCommentLines(existing)) line.trim(),
  };
  final bool needsBazelLinks = !patterns.any(
    const <String>{'/bazel-*', '/bazel-*/', 'bazel-*', 'bazel-*/'}.contains,
  );
  final bool needsUserBazelRc =
      usesUserBazelRc &&
      !patterns.any(
        const <String>{'.bazelrc.user', '/.bazelrc.user'}.contains,
      );
  if (needsBazelLinks || needsUserBazelRc) {
    final String reason = <String>[
      if (needsBazelLinks)
        'Bazel convenience symlinks created at the workspace root',
      if (needsUserBazelRc) 'your own settings in .bazelrc.user',
    ].join(' and ');
    additions.add(
      ExistingFileAddition(
        displayPath: '.gitignore',
        reason: 'Ignore $reason.',
        snippet: <String>[
          if (needsBazelLinks) '/bazel-*',
          if (needsUserBazelRc) '.bazelrc.user',
        ].join('\n'),
      ),
    );
  }
}

/// Plans `.bazelignore`, creating it or printing the missing [entries].
///
/// Comment lines in [entries] are written to a new file as context, but are
/// not treated as missing entries when `.bazelignore` already exists.
void planBazelIgnore(
  String workspaceRoot, {
  required String? existing,
  required List<String> entries,
  required List<PlannedFileCreate> creates,
  required List<ExistingFileAddition> additions,
}) {
  if (entries.isEmpty) return;
  if (existing == null) {
    creates.add(
      PlannedFileCreate(
        absolutePath: p.join(workspaceRoot, '.bazelignore'),
        displayPath: '.bazelignore',
        content: '${entries.join('\n')}\n',
      ),
    );
    return;
  }

  final activeLines = <String>{
    for (final String line in nonCommentLines(existing))
      _normalizeBazelIgnoreLine(line),
  };
  final missing = <String>[
    for (final String entry in entries)
      if (!entry.trimLeft().startsWith('#') &&
          !activeLines.contains(_normalizeBazelIgnoreLine(entry)))
        entry,
  ];
  if (missing.isEmpty) return;
  additions.add(
    ExistingFileAddition(
      displayPath: '.bazelignore',
      reason: 'Ignore the example app until it is wired into the workspace.',
      snippet: missing.join('\n'),
    ),
  );
}

String _normalizeBazelIgnoreLine(String line) {
  String value = line.trim();
  if (value.startsWith('/')) value = value.substring(1);
  if (value.endsWith('/')) value = value.substring(0, value.length - 1);
  return value;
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
