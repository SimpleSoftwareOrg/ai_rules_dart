/// CLI option parsing for `bazel run @rules_flutter//tools/init`.
library;

import 'package:args/args.dart';
import 'package:rules_flutter_init/src/inspect.dart' show knownPlatforms;

/// Parsed command-line options for `init`.
class InitOptions {
  /// Creates parsed [InitOptions].
  const InitOptions({
    required this.cwd,
    required this.bazel,
    required this.dryRun,
    required this.runPub,
    required this.runGazelle,
    required this.platforms,
    required this.help,
  });

  /// Parses [args] with [environment] defaults (`BUILD_WORKING_DIRECTORY`, `BAZEL`).
  factory InitOptions.parse(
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

    final List<String>? platforms = _parsePlatforms(
      results['platforms'] as String?,
      parser.usage,
    );

    return InitOptions(
      cwd: resolvedCwd,
      bazel: resolvedBazel,
      dryRun: results['dry-run'] as bool,
      runPub: results['pub'] as bool,
      runGazelle: results['gazelle'] as bool,
      platforms: platforms,
      help: results['help'] as bool,
    );
  }

  /// Project directory (contains `pubspec.yaml`).
  final String cwd;

  /// Bazel executable name or path.
  final String bazel;

  /// Whether to preview changes and commands without modifying files.
  final bool dryRun;

  /// Whether to run `@rules_flutter//flutter:pub -- get` if `pubspec.lock` is missing.
  final bool runPub;

  /// Whether to run `//:gazelle` when the workspace configures Gazelle.
  final bool runGazelle;

  /// Optional `--platforms` subset (`android`, `ios`, `macos`, `linux`, `windows`, `web`).
  final List<String>? platforms;

  /// Whether `--help` was requested.
  final bool help;

  /// Formatted CLI usage text.
  static String usageText() => _buildParser().usage;

  static ArgParser _buildParser() {
    return ArgParser()
      ..addFlag(
        'dry-run',
        abbr: 'n',
        negatable: false,
        help: 'Print the file plan and diffs without writing files or running Bazel.',
      )
      ..addOption(
        'cwd',
        valueHelp: 'path',
        help: 'Flutter project directory (defaults to BUILD_WORKING_DIRECTORY or cwd).',
      )
      ..addOption(
        'bazel',
        valueHelp: 'path',
        help: r'Bazel executable (defaults to $BAZEL, then `bazel`).',
      )
      ..addFlag(
        'pub',
        defaultsTo: true,
        help: 'Run @rules_flutter//flutter:pub -- get when pubspec.lock is missing.',
      )
      ..addFlag(
        'gazelle',
        defaultsTo: true,
        help: 'Run //:gazelle when MODULE.bazel declares Gazelle and flutter.pub.',
      )
      ..addOption(
        'platforms',
        valueHelp: 'list',
        help: 'Comma-separated platforms to initialize (android,ios,macos,linux,windows,web).',
      )
      ..addFlag(
        'help',
        abbr: 'h',
        negatable: false,
        help: 'Show this help message.',
      );
  }
}

List<String>? _parsePlatforms(String? raw, String usage) {
  if (raw == null || raw.trim().isEmpty) return null;
  final out = <String>[];
  for (final String part in raw.split(',')) {
    final String name = part.trim().toLowerCase();
    if (name.isEmpty) continue;
    if (!knownPlatforms.contains(name)) {
      throw InitUsageException(
        'Unknown platform `$name` in --platforms (expected: ${knownPlatforms.join(', ')}).',
        usage,
      );
    }
    if (!out.contains(name)) out.add(name);
  }
  return out..sort();
}

/// Raised when invalid CLI flags or arguments are passed.
class InitUsageException implements Exception {
  /// Creates an [InitUsageException].
  const InitUsageException(this.message, this.usage);

  /// Error detail.
  final String message;

  /// CLI usage summary.
  final String usage;
}
