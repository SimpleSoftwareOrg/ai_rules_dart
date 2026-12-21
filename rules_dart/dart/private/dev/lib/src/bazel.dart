/// Runs `bazel build` for the dev loop and reads what it produced.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:rules_dart_dev/src/build_events.dart';
import 'package:rules_dart_dev/src/options.dart';

/// The `bazel build` command line of the dev tool.
///
/// The kernel-forcing flags come after [extraArgs] so neither `-c opt` nor
/// `auto_binary_mode = exe` in user arguments or `.bazelrc` can turn an `auto`
/// target into an `exe`.
List<String> devBuildArgs({
  required String autoBinaryModeFlag,
  required String eventsPath,
  required String target,
  List<String> startupArgs = const <String>[],
  List<String> extraArgs = const <String>[],
}) => <String>[
  ...startupArgs,
  'build',
  '--output_groups=+snapshot',
  '--build_event_json_file=$eventsPath',
  ...extraArgs,
  '-c',
  'fastbuild',
  '--$autoBinaryModeFlag=kernel',
  '--',
  target,
];

/// The `bazel query` command line that reads [target]'s `compile_mode`.
List<String> devCompileModeQueryArgs({
  required String target,
  List<String> startupArgs = const <String>[],
}) => <String>[...startupArgs, 'query', '--output=build', '--', target];

/// Reads a target's `compile_mode` from `bazel query --output=build` output.
///
/// An omitted attribute holds the rule's default, `exe`.
String parseCompileModeFromBuildQuery(String output) {
  final RegExpMatch? match = RegExp(r'''compile_mode\s*=\s*"([^"]+)"''')
      .firstMatch(output);
  return match?.group(1) ?? 'exe';
}

/// A failed `bazel build`.
class BuildFailure implements Exception {
  /// A build of [target] that exited with [exitCode].
  BuildFailure(this.exitCode, this.target);

  /// Bazel's exit code.
  final int exitCode;

  /// What was built.
  final String target;

  @override
  String toString() =>
      'the build of $target failed (bazel exit code $exitCode); see above';
}

/// A `bazel build` the dev tool runs.
class Bazel {
  /// Creates a Bazel runner in [workspace].
  Bazel({
    required this.executable,
    required this.workspace,
    required this.autoBinaryModeFlag,
    required this.extraArgs,
    required this.startupArgs,
    required this.environment,
    required this.scratch,
    required this.log,
  });

  /// The Bazel client.
  final String executable;

  /// The workspace directory Bazel runs in.
  final String workspace;

  /// The `//dart:auto_binary_mode` flag label, with its repository prefix.
  final String autoBinaryModeFlag;

  /// `--bazel-arg` values.
  final List<String> extraArgs;

  /// `--bazel-startup-arg` values.
  final List<String> startupArgs;

  /// The environment Bazel runs in.
  final Map<String, String> environment;

  /// A directory for the build event file.
  final String scratch;

  /// Where Bazel's output is copied.
  final StringSink log;

  Process? _active;

  /// Stops a build in progress, if any.
  Future<void> cancel() async {
    final Process? active = _active;
    if (active == null) return;
    try {
      active.kill();
      await active.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      active.kill(ProcessSignal.sigkill);
      await active.exitCode;
    } on ProcessException {
      // The process already ended.
    }
  }

  /// Reads [target]'s own `compile_mode` attribute with `bazel query`.
  Future<String> compileMode(String target) async {
    final List<String> args = devCompileModeQueryArgs(
      target: target,
      startupArgs: startupArgs,
    );
    log.writeln('dev: $executable ${args.join(' ')}');
    final Process process;
    try {
      process = await Process.start(
        executable,
        args,
        workingDirectory: workspace,
        environment: environment,
        includeParentEnvironment: false,
      );
    } on ProcessException catch (e) {
      throw DevUsageException(
        'cannot start Bazel (`$executable`): ${e.message}. Pass '
        '--bazel=<path> or set BAZEL.',
      );
    }
    final Future<String> stdoutText = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final Future<String> stderrText = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final int code = await process.exitCode;
    final String output = await stdoutText;
    final String errors = await stderrText;
    if (errors.isNotEmpty) log.write(errors);
    if (code != 0) {
      throw DevUsageException(
        'cannot read the compile_mode of $target (`bazel query` exited with '
        'code $code).',
      );
    }
    return parseCompileModeFromBuildQuery(output);
  }

  /// Builds [target] and returns its outputs, or throws [BuildFailure].
  Future<BuildOutputs> build(String target) async {
    Directory(scratch).createSync(recursive: true);
    final events = File('$scratch/build_events.json');
    try {
      final List<String> args = devBuildArgs(
        autoBinaryModeFlag: autoBinaryModeFlag,
        eventsPath: events.path,
        target: target,
        startupArgs: startupArgs,
        extraArgs: extraArgs,
      );
      log.writeln('dev: $executable ${args.join(' ')}');
      final int code;
      try {
        final Process process = await Process.start(
          executable,
          args,
          workingDirectory: workspace,
          environment: environment,
          includeParentEnvironment: false,
        );
        _active = process;
        await Future.wait(<Future<void>>[
          process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .forEach(log.write),
          process.stderr
              .transform(const Utf8Decoder(allowMalformed: true))
              .forEach(log.write),
        ]);
        code = await process.exitCode;
      } on ProcessException catch (e) {
        throw DevUsageException(
          'cannot start Bazel (`$executable`): ${e.message}. Pass '
          '--bazel=<path> or set BAZEL.',
        );
      } finally {
        _active = null;
      }
      if (code != 0) throw BuildFailure(code, target);
      if (!events.existsSync()) {
        throw BuildFailure(code == 0 ? 1 : code, target);
      }
      try {
        return BuildOutputs.read(events);
      } on FormatException catch (e) {
        log.writeln('dev: failed to read build events: $e');
        throw BuildFailure(1, target);
      }
    } finally {
      if (events.existsSync()) events.deleteSync();
    }
  }
}
