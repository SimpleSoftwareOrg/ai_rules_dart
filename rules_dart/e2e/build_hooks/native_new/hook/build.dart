// Builds a library that needs macOS 14 whatever the app's minimum, as a hook
// that brings a finished library would.
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    await CBuilder.library(
      name: 'native_new',
      assetName: 'native_new.dart',
      sources: ['src/native_new.c'],
      flags: [
        if (input.config.code.targetOS == OS.macOS) '-mmacos-version-min=14.0',
      ],
    ).run(
      input: input,
      output: output,
      logger: Logger('')..onRecord.listen((r) => print(r.message)),
    );
  });
}
