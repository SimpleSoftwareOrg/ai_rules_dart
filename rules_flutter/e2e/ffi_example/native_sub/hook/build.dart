// Compiles src/native_sub.c into the package's one code asset, with the C
// compiler the build gives the hook. Unlike sqlite3, which rules_dart
// replaces with a Bazel-built library on Apple OSes, nothing replaces this
// hook: on macOS too the app carries the library it builds.
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    await CBuilder.library(
      name: 'native_sub',
      assetName: 'native_sub.dart',
      sources: ['src/native_sub.c'],
    ).run(
      input: input,
      output: output,
      logger: Logger('')..onRecord.listen((r) => print(r.message)),
    );
  });
}
