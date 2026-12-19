/// Command-line options for `@rules_dart//dart:ide`.
library;

/// Error thrown when `@rules_dart//dart:ide` is invoked with invalid arguments
/// or encounters a workspace conflict it must refuse to overwrite.
class IdeUsageException implements Exception {
  /// Creates an [IdeUsageException] with [message].
  IdeUsageException(this.message);

  /// The human-readable error message.
  final String message;

  @override
  String toString() => message;
}

/// Usage text printed for `--help`.
const String ideUsage = r'''
Usage: bazel run @rules_dart//dart:ide -- [options]

Writes .dart_tool/package_config.json and .dart_tool/package_graph.json for
every Dart package (or pub workspace) in the repository and links generated
.dart files into the source tree without building kernels or executables.

Options:
  --target=<pattern>        Bazel target or pattern to inspect (repeatable; default //...)
  --check                   Check whether configs and generated links are up to date; exit 1 if stale
  --bazel=<path>            Bazel executable (defaults to $BAZEL or bazel)
  --bazel-startup-arg=<arg> Extra startup argument passed before bazel build (repeatable)
  --bazel-arg=<arg>         Extra argument passed to bazel build (repeatable)
  -h, --help                Show this help message
''';

/// Parsed command-line options for `@rules_dart//dart:ide`.
class IdeOptions {
  IdeOptions._({
    required this.targets,
    required this.check,
    required this.help,
    required this.bazel,
    required this.bazelStartupArgs,
    required this.bazelArgs,
  });

  /// Parses [argv], throwing [IdeUsageException] on unknown or malformed flags.
  factory IdeOptions.parse(List<String> argv) {
    final targets = <String>[];
    final bazelStartupArgs = <String>[];
    final bazelArgs = <String>[];
    var check = false;
    var help = false;
    String? bazel;

    for (var i = 0; i < argv.length; i++) {
      final String arg = argv[i];
      if (arg == '-h' || arg == '--help') {
        help = true;
        continue;
      }
      if (arg == '--check') {
        check = true;
        continue;
      }
      String readValue(String flag) {
        final int eq = arg.indexOf('=');
        if (eq >= 0) {
          final String val = arg.substring(eq + 1);
          if (val.isEmpty) {
            throw IdeUsageException('$flag needs a value: $flag=<value>');
          }
          return val;
        }
        if (i + 1 >= argv.length || argv[i + 1].isEmpty) {
          throw IdeUsageException('$flag needs a value: $flag=<value>');
        }
        return argv[++i];
      }

      if (arg == '--target' || arg.startsWith('--target=')) {
        targets.add(readValue('--target'));
      } else if (arg == '--bazel' || arg.startsWith('--bazel=')) {
        bazel = readValue('--bazel');
      } else if (arg == '--bazel-startup-arg' ||
          arg.startsWith('--bazel-startup-arg=')) {
        bazelStartupArgs.add(readValue('--bazel-startup-arg'));
      } else if (arg == '--bazel-arg' || arg.startsWith('--bazel-arg=')) {
        bazelArgs.add(readValue('--bazel-arg'));
      } else if (!arg.startsWith('-')) {
        targets.add(arg);
      } else {
        throw IdeUsageException('unknown option `$arg`\n\n$ideUsage');
      }
    }

    return IdeOptions._(
      targets: List<String>.unmodifiable(
        targets.isEmpty ? const <String>['//...'] : targets,
      ),
      check: check,
      help: help,
      bazel: bazel,
      bazelStartupArgs: List<String>.unmodifiable(bazelStartupArgs),
      bazelArgs: List<String>.unmodifiable(bazelArgs),
    );
  }

  /// Target patterns to query with the IDE aspect (defaults to `['//...']`).
  final List<String> targets;

  /// Whether to verify existing files and links without modifying disk.
  final bool check;

  /// Whether `--help` or `-h` was requested.
  final bool help;

  /// Explicit Bazel binary path, or `null` to use `$BAZEL` / `bazel`.
  final String? bazel;

  /// Additional startup arguments passed before `bazel build`.
  final List<String> bazelStartupArgs;

  /// Additional arguments forwarded to `bazel build`.
  final List<String> bazelArgs;
}
