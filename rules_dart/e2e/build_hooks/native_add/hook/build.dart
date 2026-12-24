// Compiles src/native_add.c into the package's one code asset, with the C
// compiler the build gives the hook.
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    if (Platform.isMacOS) await _toolsOfConfigureAndMake(input);
    await CBuilder.library(
      name: 'native_add',
      assetName: 'native_add.dart',
      sources: ['src/native_add.c'],
    ).run(
      input: input,
      output: output,
      logger: Logger('')..onRecord.listen((r) => print(r.message)),
    );
  });
}

/// What the `./configure` and `make` of a package run (libsodium's in
/// package:sodium): programs of /bin (`expr`) and /usr/bin (`sed`), and the
/// compiler on files of the directory it is in.
Future<void> _toolsOfConfigureAndMake(BuildInput input) async {
  final dir = Directory.fromUri(input.outputDirectory.resolve('configure/'))
    ..createSync(recursive: true);
  File.fromUri(dir.uri.resolve('one.c')).writeAsStringSync('int one = 1;\n');
  final tools = input.config.code.cCompiler!;
  for (final (tool, args) in [
    ('expr', ['1', '+', '1']),
    ('sed', ['-n', 'p', 'one.c']),
    (tools.compiler.toFilePath(), ['-c', 'one.c', '-o', 'one.o']),
  ]) {
    final run = await Process.run(tool, args, workingDirectory: dir.path);
    if (run.exitCode != 0) throw Exception('$tool $args: ${run.stderr}');
  }
  if (!File.fromUri(dir.uri.resolve('one.o')).existsSync()) {
    throw Exception('${tools.compiler} made no one.o in ${dir.path}');
  }
}
