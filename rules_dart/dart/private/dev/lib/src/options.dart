/// Command-line options for `@rules_dart//dart:dev`.
library;

/// Thrown when the command line cannot be used.
class DevUsageException implements Exception {
  /// Creates a usage error with [message].
  DevUsageException(this.message);

  /// What went wrong and how to fix it.
  final String message;

  @override
  String toString() => message;
}

/// Usage text printed for `--help`.
const String devUsage = r'''
Usage: bazel run @rules_dart//dart:dev -- run --bazel-target=<label> [options] [-- <program args>]

Builds a `dart_binary` target as a kernel and runs it with the Dart VM
service, then hot reloads it on demand or when a Dart source file changes.

Commands:
  run                       Build and run the target.

Options:
  --bazel-target=<label>    The `dart_binary` target to run (required).
  --watch                   Rebuild and reload when a Dart source file changes.
  --bazel=<path>            Bazel executable (defaults to $BAZEL, then bazel).
  --bazel-startup-arg=<arg> Extra startup argument passed before bazel build (repeatable).
  --bazel-arg=<arg>         Extra argument passed to bazel build (repeatable).
  -h, --help                Show this help message.

Keys in the terminal:
  r                         Rebuild and hot reload.
  R                         Rebuild and restart the program.
  q                         Quit and stop the program.

Arguments after `--` are passed to the program.
''';

/// Parsed command-line options for `@rules_dart//dart:dev`.
class DevOptions {
  DevOptions._({
    required this.command,
    required this.target,
    required this.watch,
    required this.bazel,
    required this.bazelStartupArgs,
    required this.bazelArgs,
    required this.programArgs,
    required this.help,
  });

  /// Parses [argv], throwing [DevUsageException] on invalid input.
  factory DevOptions.parse(List<String> argv) {
    String? command;
    String? target;
    var watch = false;
    var help = false;
    String? bazel;
    final startupArgs = <String>[];
    final bazelArgs = <String>[];
    final programArgs = <String>[];

    var index = 0;
    while (index < argv.length) {
      final String arg = argv[index];
      if (arg == '--') {
        index++;
        break;
      }
      index++;
      if (arg == '-h' || arg == '--help') {
        help = true;
        continue;
      }
      if (arg == '--watch') {
        watch = true;
        continue;
      }

      String value(String flag) {
        final int eq = arg.indexOf('=');
        if (eq >= 0) {
          final String v = arg.substring(eq + 1);
          if (v.isEmpty) {
            throw DevUsageException('$flag needs a value: $flag=<value>');
          }
          return v;
        }
        if (index >= argv.length || argv[index].isEmpty) {
          throw DevUsageException('$flag needs a value: $flag=<value>');
        }
        return argv[index++];
      }

      if (arg == '--bazel-target' || arg.startsWith('--bazel-target=')) {
        if (target != null) {
          throw DevUsageException('pass only one --bazel-target.');
        }
        target = value('--bazel-target');
      } else if (arg == '--bazel' || arg.startsWith('--bazel=')) {
        bazel = value('--bazel');
      } else if (arg == '--bazel-arg' || arg.startsWith('--bazel-arg=')) {
        bazelArgs.add(value('--bazel-arg'));
      } else if (arg == '--bazel-startup-arg' ||
          arg.startsWith('--bazel-startup-arg=')) {
        startupArgs.add(value('--bazel-startup-arg'));
      } else if (arg.startsWith('-')) {
        throw DevUsageException('unknown option `$arg`\n\n$devUsage');
      } else if (command == null) {
        command = arg;
      } else {
        throw DevUsageException(
          'unexpected argument `$arg`; put program arguments after `--`.\n\n$devUsage',
        );
      }
    }
    programArgs.addAll(argv.skip(index));

    if (help) {
      return DevOptions._(
        command: command,
        target: target,
        watch: watch,
        bazel: bazel,
        bazelStartupArgs: List<String>.unmodifiable(startupArgs),
        bazelArgs: List<String>.unmodifiable(bazelArgs),
        programArgs: List<String>.unmodifiable(programArgs),
        help: true,
      );
    }
    if (command == null) {
      throw DevUsageException('missing command; use `run`.\n\n$devUsage');
    }
    if (command != 'run') {
      throw DevUsageException(
        'unknown command `$command`; use `run`.\n\n$devUsage',
      );
    }
    if (target == null || target.isEmpty) {
      throw DevUsageException(
        'name the target with --bazel-target=<label>, for example '
        '--bazel-target=//server:app',
      );
    }
    return DevOptions._(
      command: command,
      target: target,
      watch: watch,
      bazel: bazel,
      bazelStartupArgs: List<String>.unmodifiable(startupArgs),
      bazelArgs: List<String>.unmodifiable(bazelArgs),
      programArgs: List<String>.unmodifiable(programArgs),
      help: false,
    );
  }

  /// The subcommand, `run`.
  final String? command;

  /// The `--bazel-target` label.
  final String? target;

  /// Whether `--watch` was given.
  final bool watch;

  /// Explicit Bazel executable, or null for `$BAZEL` / `bazel`.
  final String? bazel;

  /// Extra arguments placed before `bazel build`.
  final List<String> bazelStartupArgs;

  /// Extra arguments placed after `bazel build` options.
  final List<String> bazelArgs;

  /// Arguments passed to the program after `--`.
  final List<String> programArgs;

  /// Whether `--help` or `-h` was asked for.
  final bool help;
}
