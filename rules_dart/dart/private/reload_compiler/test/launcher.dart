/// Starts `reload_series.dart`, which Bazel builds with the SDK's own tools.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// The program that `reload_compiler_program` built.
class SeriesProgram {
  /// Finds it by the runfiles path of its [manifest].
  SeriesProgram(String manifest) {
    final runfiles = Runfiles.create();
    final files = jsonDecode(
      File(runfiles.rlocation(manifest)).readAsStringSync(),
    ) as Map<String, dynamic>;
    String path(String name) =>
        File(runfiles.rlocation(files[name] as String)).absolute.path;
    _runtime = path('dartaotruntime');
    _program = path('program');
    _platform = path('platform');
  }

  /// The folder `packages` beside the file at a runfiles path.
  static String folder(String path) =>
      '${File(Runfiles.create().rlocation(path)).parent.path}/packages';

  late final String _runtime;
  late final String _program;
  late final String _platform;

  List<String> _arguments(List<String> arguments) => [
    // Most of the work is to read the platform: with room for it there is less
    // to collect.
    '--new_gen_semi_max_size=64',
    _program,
    '--platform=$_platform',
    ...arguments,
  ];

  /// Runs it, and gives its exit code and what it printed.
  Future<(int, String)> run(List<String> arguments) async {
    final ProcessResult result = await Process.run(
      _runtime,
      _arguments(arguments),
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    return (result.exitCode, '${result.stdout}${result.stderr}');
  }

  /// Runs it with this program's own output.
  Future<int> show(List<String> arguments) async {
    final Process process = await Process.start(
      _runtime,
      _arguments(arguments),
      mode: ProcessStartMode.inheritStdio,
    );
    return await process.exitCode;
  }
}
